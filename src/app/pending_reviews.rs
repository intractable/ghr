use super::*;

pub(super) fn review_comment_target_label(target: ReviewCommentTarget) -> &'static str {
    match target {
        ReviewCommentTarget::Pending => "add to pending review",
        ReviewCommentTarget::Direct => "post directly",
    }
}

fn comment_excerpt(body: &str) -> String {
    let line = body
        .lines()
        .map(str::trim)
        .find(|line| !line.is_empty())
        .unwrap_or("");
    truncate_text(line, 80)
}

/// Pending comments compared by what the view shows, so an unchanged refresh keeps indices.
fn same_pending_comments(left: &[&CommentPreview], right: &[CommentPreview]) -> bool {
    left.len() == right.len()
        && left.iter().zip(right).all(|(left, right)| {
            left.id == right.id
                && left.updated_at == right.updated_at
                && left.body == right.body
                && left
                    .review
                    .as_ref()
                    .map(|review| (review.line, review.is_outdated))
                    == right
                        .review
                        .as_ref()
                        .map(|review| (review.line, review.is_outdated))
        })
}

impl AppState {
    pub(super) fn apply_pending_review(&mut self, item_id: &str, review: Option<PendingReview>) {
        let Some(review) = review else {
            self.pending_reviews.remove(item_id);
            return;
        };
        let unsaved_summary = self
            .pending_reviews
            .get(item_id)
            .filter(|current| current.review_id == review.review_id)
            .and_then(|current| current.unsaved_summary.clone());
        let mut state = PendingReviewState::from_github(review);
        state.unsaved_summary = unsaved_summary;
        self.pending_reviews.insert(item_id.to_string(), state);
    }

    /// A load whose pending review query failed keeps the pending comments already shown.
    pub(super) fn keep_cached_pending_comments(
        &self,
        item_id: &str,
        result: &mut CommentFetchResult,
    ) {
        if result.pending_review.is_some() {
            return;
        }
        let Some(DetailState::Loaded(cached)) = self.details.get(item_id) else {
            return;
        };
        let before = result.comments.len();
        result.comments.extend(
            cached
                .iter()
                .filter(|comment| comment.is_pending_review_comment())
                .cloned(),
        );
        if result.comments.len() != before {
            result.comments.sort_by_key(|comment| comment.created_at);
        }
    }

    pub(super) fn replace_pending_comments(&mut self, item_id: &str, pending: Vec<CommentPreview>) {
        let is_current = self.current_item().is_some_and(|item| item.id == item_id);
        let track_selection = is_current && !self.comment_selection_cleared();
        let selected_id = if track_selection {
            self.current_comments()
                .and_then(|comments| comments.get(self.selected_comment_index))
                .and_then(|comment| comment.id)
        } else {
            None
        };
        let Some(DetailState::Loaded(comments)) = self.details.get_mut(item_id) else {
            return;
        };
        let current = comments
            .iter()
            .filter(|comment| comment.is_pending_review_comment())
            .collect::<Vec<_>>();
        if same_pending_comments(&current, &pending) {
            return;
        }
        comments.retain(|comment| !comment.is_pending_review_comment());
        comments.extend(pending);
        comments.sort_by_key(|comment| comment.created_at);
        if !track_selection {
            return;
        }
        let selected_index =
            selected_id.and_then(|id| comments.iter().position(|comment| comment.id == Some(id)));
        match selected_index {
            Some(index) => self.selected_comment_index = index,
            None => self.clear_selected_comment(),
        }
    }

    pub(super) fn remove_local_comment(&mut self, item_id: &str, comment_id: Option<u64>) {
        let Some(comment_id) = comment_id else {
            return;
        };
        let Some(DetailState::Loaded(comments)) = self.details.get_mut(item_id) else {
            return;
        };
        let Some(index) = comments
            .iter()
            .position(|comment| comment.id == Some(comment_id))
        else {
            return;
        };
        comments.remove(index);
        if self.current_item().is_some_and(|item| item.id == item_id) {
            if self.selected_comment_index == index {
                self.clear_selected_comment();
            } else if self.selected_comment_index > index && !self.comment_selection_cleared() {
                self.selected_comment_index -= 1;
            }
        }
    }

    pub(super) fn ensure_current_pending_review_refresh(
        &mut self,
        interval: Duration,
        tx: &UnboundedSender<AppMsg>,
    ) -> bool {
        let Some(item) = self.current_item().cloned() else {
            return false;
        };
        if self.start_pending_review_refresh_if_due(&item, Instant::now(), interval) {
            start_pending_review_load(item, tx.clone());
        }
        false
    }

    pub(super) fn start_pending_review_refresh_if_due(
        &mut self,
        item: &WorkItem,
        now: Instant,
        interval: Duration,
    ) -> bool {
        if !self.pending_review_refresh_due(item, now, interval) {
            return false;
        }
        self.pending_review_refreshing.insert(item.id.clone());
        self.pending_review_refresh_requested_at
            .insert(item.id.clone(), now);
        true
    }

    pub(super) fn pending_review_refresh_due(
        &self,
        item: &WorkItem,
        now: Instant,
        interval: Duration,
    ) -> bool {
        if interval.is_zero()
            || item.kind != ItemKind::PullRequest
            || item.number.is_none()
            || self.pending_review_refresh_paused()
            || self.pending_review_refreshing.contains(&item.id)
            || self.details_refreshing.contains(&item.id)
            || !matches!(self.details.get(&item.id), Some(DetailState::Loaded(_)))
        {
            return false;
        }
        // A full comment load also loads the pending review.
        [
            self.pending_review_refresh_requested_at.get(&item.id),
            self.comments_refresh_requested_at.get(&item.id),
        ]
        .into_iter()
        .flatten()
        .max()
        .is_none_or(|last| now.saturating_duration_since(*last) >= interval)
    }

    /// Replacing the pending comments while a dialog edits one would shift the comment it targets.
    fn pending_review_refresh_paused(&self) -> bool {
        self.comment_dialog.is_some()
            || self.posting_comment
            || self.review_comment_delete_dialog.is_some()
            || self.pending_review_discard_dialog.is_some()
            || self.deleting_review_comment
            || self.review_submit_running
    }

    /// `None` means the user has not chosen yet. While a pending review exists the target is pending,
    /// since GitHub rejects direct comments and replies until it is submitted or discarded.
    pub(super) fn review_comment_target_for(&self, item_id: &str) -> Option<ReviewCommentTarget> {
        if self.pending_reviews.contains_key(item_id) {
            return Some(ReviewCommentTarget::Pending);
        }
        self.review_comment_targets
            .get(item_id)
            .copied()
            .or(self.review_comment_target_default)
    }

    pub(super) fn show_review_comment_target_prompt(&mut self, action: ReviewCommentTargetAction) {
        self.review_comment_target_prompt = Some(ReviewCommentTargetPrompt { action });
        self.status = "start a pending review, or post directly?".to_string();
    }

    pub(super) fn handle_review_comment_target_prompt_key(&mut self, key: KeyEvent) {
        match key.code {
            KeyCode::Esc | KeyCode::Char('q') => {
                self.review_comment_target_prompt = None;
                self.status = "comment cancelled".to_string();
            }
            KeyCode::Char('p') | KeyCode::Char('P') => {
                self.choose_review_comment_target(ReviewCommentTarget::Pending)
            }
            KeyCode::Char('d') | KeyCode::Char('D') => {
                self.choose_review_comment_target(ReviewCommentTarget::Direct)
            }
            _ => {}
        }
    }

    fn choose_review_comment_target(&mut self, target: ReviewCommentTarget) {
        let Some(prompt) = self.review_comment_target_prompt.take() else {
            return;
        };
        let Some(item_id) = self.current_item().map(|item| item.id.clone()) else {
            self.status = "nothing selected".to_string();
            return;
        };
        self.review_comment_targets.insert(item_id, target);
        match prompt.action {
            ReviewCommentTargetAction::Review => self.start_review_comment_dialog(),
            ReviewCommentTargetAction::Reply => self.start_reply_to_selected_comment(),
        }
    }

    pub(super) fn toggle_comment_dialog_target(&mut self) {
        let Some(item_id) = self.current_item().map(|item| item.id.clone()) else {
            return;
        };
        let pending_exists = self.pending_reviews.contains_key(&item_id);
        let Some(dialog) = &mut self.comment_dialog else {
            return;
        };
        let Some(target) = dialog.target else {
            self.status =
                "the comment target applies to inline review comments and replies".to_string();
            return;
        };
        if pending_exists {
            self.status = DIRECT_COMMENT_BLOCKED_STATUS.to_string();
            return;
        }
        let next = match target {
            ReviewCommentTarget::Pending => ReviewCommentTarget::Direct,
            ReviewCommentTarget::Direct => ReviewCommentTarget::Pending,
        };
        dialog.target = Some(next);
        self.review_comment_targets.insert(item_id, next);
        self.status = format!("comment target: {}", review_comment_target_label(next));
    }

    pub(super) fn start_delete_selected_review_comment(&mut self, area: Option<Rect>) {
        let Some(item) = self.current_item().cloned() else {
            self.status = "nothing selected".to_string();
            return;
        };
        if item.kind != ItemKind::PullRequest || item.number.is_none() {
            self.status = "selected item is not a pull request".to_string();
            return;
        }
        if self.deleting_review_comment {
            self.status = "comment delete already running".to_string();
            return;
        }
        let Some(comment) = self
            .current_selected_comment()
            .filter(|_| self.selected_diff_comment_is_visible(area))
            .cloned()
        else {
            self.status = "no comment selected; press n / p to focus an inline comment".to_string();
            return;
        };
        let Some(review) = comment.review.as_ref() else {
            self.status = "selected comment is not an inline review comment".to_string();
            return;
        };
        let Some(node_id) = review
            .node_id
            .clone()
            .filter(|_| comment.can_delete_review_comment())
        else {
            self.status = "selected comment cannot be deleted".to_string();
            return;
        };
        let pending = review.is_pending;
        self.review_comment_delete_dialog = Some(ReviewCommentDeleteDialog {
            item,
            comment_id: comment.id,
            node_id,
            pending,
            location: review_comment_label(review),
            excerpt: comment_excerpt(&comment.body),
        });
        self.status = if pending {
            "confirm delete pending comment".to_string()
        } else {
            "confirm delete posted comment".to_string()
        };
    }

    pub(super) fn handle_review_comment_delete_key(
        &mut self,
        key: KeyEvent,
        tx: &UnboundedSender<AppMsg>,
    ) {
        self.handle_review_comment_delete_key_with_submit(key, |dialog| {
            start_review_comment_delete(dialog, tx.clone());
        });
    }

    pub(super) fn handle_review_comment_delete_key_with_submit<F>(
        &mut self,
        key: KeyEvent,
        mut submit: F,
    ) where
        F: FnMut(ReviewCommentDeleteDialog),
    {
        match key.code {
            KeyCode::Esc | KeyCode::Char('n') | KeyCode::Char('q') => {
                self.review_comment_delete_dialog = None;
                self.status = "delete cancelled".to_string();
            }
            KeyCode::Enter | KeyCode::Char('y') | KeyCode::Char('Y') => {
                let Some(dialog) = self.review_comment_delete_dialog.take() else {
                    return;
                };
                self.deleting_review_comment = true;
                self.message_dialog = Some(info_message_dialog(
                    "Deleting Comment",
                    "Waiting for GitHub to delete the comment...",
                ));
                self.status = "deleting comment".to_string();
                submit(dialog);
            }
            _ => {}
        }
    }

    pub(super) fn start_pending_review_discard_dialog(&mut self) {
        let Some(item) = self.current_item().cloned() else {
            self.status = "nothing selected".to_string();
            return;
        };
        if item.kind != ItemKind::PullRequest || item.number.is_none() {
            self.status = "selected item is not a pull request".to_string();
            return;
        }
        let Some(pending) = self.pending_reviews.get(&item.id) else {
            self.status = "no pending review to discard".to_string();
            return;
        };
        if self.review_submit_running {
            self.status = "review action already running".to_string();
            return;
        }
        self.pending_review_discard_dialog = Some(PendingReviewDiscardDialog {
            review_id: pending.review_id,
            comment_count: pending.comment_count,
            item,
        });
        self.status = "confirm discard pending review".to_string();
    }

    pub(super) fn handle_pending_review_discard_key(
        &mut self,
        key: KeyEvent,
        tx: &UnboundedSender<AppMsg>,
    ) {
        self.handle_pending_review_discard_key_with_submit(key, |item, review_id| {
            start_pending_review_discard(item, review_id, tx.clone());
        });
    }

    pub(super) fn handle_pending_review_discard_key_with_submit<F>(
        &mut self,
        key: KeyEvent,
        mut submit: F,
    ) where
        F: FnMut(WorkItem, u64),
    {
        match key.code {
            KeyCode::Esc | KeyCode::Char('n') | KeyCode::Char('q') => {
                self.pending_review_discard_dialog = None;
                self.status = "discard cancelled".to_string();
            }
            KeyCode::Enter | KeyCode::Char('y') | KeyCode::Char('Y') => {
                let Some(dialog) = self.pending_review_discard_dialog.take() else {
                    return;
                };
                self.review_submit_dialog = None;
                self.comment_dialog = None;
                self.pr_action_dialog = None;
                self.review_submit_running = true;
                self.message_dialog = Some(info_message_dialog(
                    "Discarding Pending Review",
                    "Waiting for GitHub to discard the pending review...",
                ));
                self.status = "discarding pending review".to_string();
                submit(dialog.item, dialog.review_id);
            }
            _ => {}
        }
    }
}
