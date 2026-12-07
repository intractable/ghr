use std::io::ErrorKind;

use anyhow::{Context, Result, anyhow, bail};
use serde::Deserialize;
use tokio::process::Command;

/// A pull request named on the command line. `repo` is `None` for a bare number, which refers to
/// the repository of the current directory.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PrRef {
    pub repo: Option<String>,
    pub number: u64,
}

/// Parses `https://github.com/OWNER/REPO/pull/N` (with any trailing path, query or fragment),
/// `OWNER/REPO#N`, `#N` or `N`.
pub fn parse_pr_ref(value: &str) -> Result<PrRef> {
    let value = value.trim();
    parse_pr_url(value)
        .or_else(|| parse_repo_number(value))
        .or_else(|| {
            parse_number(value.strip_prefix('#').unwrap_or(value))
                .map(|number| PrRef { repo: None, number })
        })
        .ok_or_else(|| {
            anyhow!(
                "invalid pull request `{value}`: expected https://github.com/OWNER/REPO/pull/N, OWNER/REPO#N, #N or N"
            )
        })
}

fn parse_pr_url(value: &str) -> Option<PrRef> {
    let rest = value
        .strip_prefix("https://")
        .or_else(|| value.strip_prefix("http://"))?;
    let rest = rest.strip_prefix("www.").unwrap_or(rest);
    let path = rest.strip_prefix("github.com/")?;
    let path = path.split(['?', '#']).next().unwrap_or_default();
    let mut segments = path.split('/');
    let owner = segments.next()?;
    let name = segments.next()?;
    if segments.next()? != "pull" {
        return None;
    }
    let number = parse_number(segments.next()?)?;
    let repo = format!("{owner}/{name}");
    is_repo_name(&repo).then_some(PrRef {
        repo: Some(repo),
        number,
    })
}

fn parse_repo_number(value: &str) -> Option<PrRef> {
    let (repo, number) = value.split_once('#')?;
    let number = parse_number(number)?;
    is_repo_name(repo).then(|| PrRef {
        repo: Some(repo.to_string()),
        number,
    })
}

fn parse_number(value: &str) -> Option<u64> {
    if value.is_empty() || !value.bytes().all(|byte| byte.is_ascii_digit()) {
        return None;
    }
    value.parse().ok().filter(|number| *number > 0)
}

fn is_repo_name(value: &str) -> bool {
    let Some((owner, name)) = value.split_once('/') else {
        return false;
    };
    let valid = |part: &str| {
        !part.is_empty()
            && part
                .chars()
                .all(|ch| ch.is_ascii_alphanumeric() || matches!(ch, '-' | '_' | '.'))
    };
    valid(owner) && valid(name)
}

/// Resolves the repository of the current directory the way `gh` does, so a bare number follows
/// `gh`'s remote and default-repo rules.
pub async fn current_repo() -> Result<String> {
    let output = Command::new("gh")
        .env("GH_PROMPT_DISABLED", "1")
        .args(["repo", "view", "--json", "nameWithOwner"])
        .output()
        .await
        .map_err(|error| {
            if error.kind() == ErrorKind::NotFound {
                anyhow!(
                    "GitHub CLI is required to resolve a bare pull request number; pass OWNER/REPO#N or a URL instead"
                )
            } else {
                anyhow!("failed to run gh repo view: {error}")
            }
        })?;
    if !output.status.success() {
        let stderr = String::from_utf8_lossy(&output.stderr);
        bail!(
            "could not resolve the repository for the current directory: {}",
            stderr.trim()
        );
    }
    let stdout = String::from_utf8(output.stdout).context("gh output was not UTF-8")?;
    parse_repo_view_output(&stdout)
}

fn parse_repo_view_output(output: &str) -> Result<String> {
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct RepoView {
        name_with_owner: String,
    }

    let view =
        serde_json::from_str::<RepoView>(output).context("failed to parse gh repo view output")?;
    if !is_repo_name(&view.name_with_owner) {
        bail!(
            "gh repo view returned an invalid repository `{}`",
            view.name_with_owner
        );
    }
    Ok(view.name_with_owner)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn pr(repo: Option<&str>, number: u64) -> PrRef {
        PrRef {
            repo: repo.map(str::to_string),
            number,
        }
    }

    #[test]
    fn parses_pull_request_urls() {
        for url in [
            "https://github.com/chenyukang/ghr/pull/42",
            "https://github.com/chenyukang/ghr/pull/42/",
            "https://github.com/chenyukang/ghr/pull/42/files",
            "https://github.com/chenyukang/ghr/pull/42/changes/abc123",
            "https://github.com/chenyukang/ghr/pull/42?diff=split",
            "https://github.com/chenyukang/ghr/pull/42#discussion_r1",
            "https://github.com/chenyukang/ghr/pull/42/files?w=1#diff-abc",
            "http://github.com/chenyukang/ghr/pull/42",
            "https://www.github.com/chenyukang/ghr/pull/42",
            "  https://github.com/chenyukang/ghr/pull/42  ",
        ] {
            assert_eq!(
                parse_pr_ref(url).expect(url),
                pr(Some("chenyukang/ghr"), 42),
                "{url}"
            );
        }
    }

    #[test]
    fn parses_repo_and_number_forms() {
        assert_eq!(
            parse_pr_ref("chenyukang/ghr#7").expect("repo#n"),
            pr(Some("chenyukang/ghr"), 7)
        );
        assert_eq!(
            parse_pr_ref("my-org/my_repo.rs#123").expect("repo#n"),
            pr(Some("my-org/my_repo.rs"), 123)
        );
        assert_eq!(parse_pr_ref("#7").expect("#n"), pr(None, 7));
        assert_eq!(parse_pr_ref("7").expect("n"), pr(None, 7));
    }

    #[test]
    fn rejects_malformed_references() {
        for value in [
            "",
            "#",
            "0",
            "#0",
            "-1",
            "7a",
            "abc",
            "chenyukang/ghr",
            "chenyukang/ghr#",
            "chenyukang/ghr#x",
            "chenyukang#7",
            "a/b/c#7",
            "/ghr#7",
            "chenyukang/#7",
            "https://github.com/chenyukang/ghr",
            "https://github.com/chenyukang/ghr/pull",
            "https://github.com/chenyukang/ghr/pull/",
            "https://github.com/chenyukang/ghr/pull/x",
            "https://github.com/chenyukang/ghr/issues/42",
            "https://github.com/chenyukang/ghr/pulls/42",
            "https://gitlab.com/chenyukang/ghr/pull/42",
            "github.com/chenyukang/ghr/pull/42",
        ] {
            assert!(parse_pr_ref(value).is_err(), "{value:?} should be rejected");
        }
    }

    #[test]
    fn invalid_reference_error_lists_accepted_forms() {
        let error = parse_pr_ref("nope").expect_err("invalid").to_string();

        assert!(error.contains("`nope`"));
        assert!(error.contains("OWNER/REPO#N"));
    }

    #[test]
    fn parses_gh_repo_view_output() {
        assert_eq!(
            parse_repo_view_output("{\"nameWithOwner\":\"chenyukang/ghr\"}\n").expect("repo view"),
            "chenyukang/ghr"
        );
        assert!(parse_repo_view_output("{}").is_err());
        assert!(parse_repo_view_output("{\"nameWithOwner\":\"\"}").is_err());
        assert!(parse_repo_view_output("not json").is_err());
    }
}
