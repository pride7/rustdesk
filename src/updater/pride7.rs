// Not in upstream RustDesk. Where pride7 finds its updates: the releases of the
// fork, or a copy of them in mainland China, where GitHub is slow. Both are
// asked at the same time and the first good answer is used, so nobody has to
// choose. What they send counts only with pride7's signature.
use super::artifact::{
    current_update_artifact_query, fetch_update_sidecar_bytes, is_plain_update_filename,
};
use crate::{
    common::{PRIDE7_RELEASE, SOFTWARE_UPDATE_URL},
    update_metadata::{verify_pride7_metadata, VerifiedUpdateArtifact},
};
use hbb_common::{bail, config::LocalConfig, log, ResultType};
use std::{
    sync::mpsc::{channel, Receiver},
    time::Duration,
};

const RELEASES: &str = "https://github.com/pride7/rustdesk/releases";
const MIRROR: &str = "https://117.72.222.17/pride7";
const LIST: &str = "pride7-update.json";
const SECOND_ANSWER_TIMEOUT: Duration = Duration::from_secs(10);
const OPTION_TRIED: &str = "pride7-update-tried";

type Found = (String, VerifiedUpdateArtifact);

/// Looks for a newer release, for the notice on the home page and auto update.
pub(crate) fn check() -> ResultType<()> {
    let answers = ask_both(None);
    let mut newest = answers.recv()?;
    let second = if newest.is_ok() {
        answers.recv_timeout(SECOND_ANSWER_TIMEOUT).ok()
    } else {
        answers.recv().ok()
    };
    if let Some(Ok(second)) = second {
        if !newest
            .as_ref()
            .is_ok_and(|first| order(&first.0) >= order(&second.0))
        {
            newest = Ok(second);
        }
    }
    let url = match &newest {
        Ok((tag, _)) if order(tag) > order(PRIDE7_RELEASE) => format!("{RELEASES}/tag/{tag}"),
        _ => String::new(),
    };
    #[cfg(feature = "flutter")]
    if !url.is_empty() {
        let event = serde_json::json!({"name": "check_software_update_finish", "url": url});
        let _ = crate::flutter::push_global_event(crate::flutter::APP_TYPE_MAIN, event.to_string());
    }
    *SOFTWARE_UPDATE_URL.lock().unwrap() = url;
    newest.map(|_| ())
}

/// The tag in the address of a pride7 release page.
pub(super) fn tag_of_page(url: &str) -> Option<&str> {
    let tag = url.strip_prefix(RELEASES)?.strip_prefix("/tag/")?;
    order(tag).map(|_| tag)
}

pub(super) fn artifact(tag: &str) -> ResultType<VerifiedUpdateArtifact> {
    let mut error = None;
    for answer in ask_both(Some(tag)) {
        match answer {
            Ok((found, artifact)) if found == tag => return Ok(artifact),
            Ok((found, _)) => log::warn!("Expected the update {tag}, got {found}"),
            Err(e) => error = Some(e),
        }
    }
    match error {
        Some(e) => Err(e),
        None => bail!("The update {tag} was not found"),
    }
}

/// The file name in a download address that `artifact` can return.
pub(super) fn file_of_download(url: &str) -> Option<&str> {
    let path = url
        .strip_prefix(RELEASES)
        .and_then(|rest| rest.strip_prefix("/download/"))
        .or_else(|| url.strip_prefix(MIRROR)?.strip_prefix('/'))?;
    let (tag, file) = path.split_once('/')?;
    (order(tag).is_some() && !file.contains(['?', '#', '%']) && is_plain_update_filename(file))
        .then_some(file)
}

/// Auto update installs a release only once: if that fails, or the package turns
/// out to be an older build, trying again would restart RustDesk over and over.
/// The update button still works.
pub(super) fn tried(page_url: &str) -> bool {
    LocalConfig::get_option(OPTION_TRIED) == page_url
}

pub(super) fn set_tried(page_url: &str) {
    LocalConfig::set_option(OPTION_TRIED.to_owned(), page_url.to_owned());
}

fn ask_both(tag: Option<&str>) -> Receiver<ResultType<Found>> {
    let (tx, rx) = channel();
    let sources: [fn(Option<&str>) -> ResultType<Found>; 2] = [ask_github, ask_mirror];
    for ask in sources {
        let (tx, tag) = (tx.clone(), tag.map(str::to_owned));
        std::thread::spawn(move || {
            let answer = ask(tag.as_deref());
            if let Err(e) = &answer {
                log::info!("No answer about pride7 updates: {e}");
            }
            // The receiver is gone when the other one was faster.
            tx.send(answer).ok();
        });
    }
    rx
}

fn ask_github(tag: Option<&str>) -> ResultType<Found> {
    match tag {
        Some(tag) => fetch_list(&format!("{RELEASES}/download/{tag}")),
        None => fetch_list(&format!("{RELEASES}/latest/download")),
    }
}

fn ask_mirror(tag: Option<&str>) -> ResultType<Found> {
    let tag = match tag {
        Some(tag) => tag.to_owned(),
        None => {
            let latest = fetch_update_sidecar_bytes(&format!("{MIRROR}/latest.json"))?;
            let latest: serde_json::Value = serde_json::from_slice(&latest)?;
            latest["tag"].as_str().unwrap_or_default().to_owned()
        }
    };
    if order(&tag).is_none() {
        bail!("The mirror has no pride7 release");
    }
    let (tag, mut artifact) = fetch_list(&format!("{MIRROR}/{tag}"))?;
    if let Some(file) = file_of_download(&artifact.url) {
        artifact.url = format!("{MIRROR}/{tag}/{file}");
    }
    Ok((tag, artifact))
}

fn fetch_list(folder: &str) -> ResultType<Found> {
    let metadata = fetch_update_sidecar_bytes(&format!("{folder}/{LIST}"))?;
    let signature = fetch_update_sidecar_bytes(&format!("{folder}/{LIST}.sig"))?;
    // pride7 has no MSI package; its EXE also updates an MSI installation.
    verify_pride7_metadata(
        &metadata,
        &signature,
        RELEASES,
        current_update_artifact_query(false),
    )
}

/// [major, minor, patch, pride7 number] of a tag like v1.5.5-pride7.6.
fn order(tag: &str) -> Option<[u32; 4]> {
    let (version, number) = tag.strip_prefix('v')?.split_once("-pride7.")?;
    let mut parts = version.split('.').chain([number]).map(|part| {
        part.bytes()
            .all(|b| b.is_ascii_digit())
            .then(|| part.parse().ok())
            .flatten()
    });
    let order = [
        parts.next()??,
        parts.next()??,
        parts.next()??,
        parts.next()??,
    ];
    parts.next().is_none().then_some(order)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pride7_update_orders_releases_by_number() {
        assert!(order("v1.5.5-pride7.13") > order("v1.5.5-pride7.9"));
        assert!(order("v1.5.6-pride7.1") > order("v1.5.5-pride7.13"));
        for tag in [
            "1.5.5",
            "v1.5.5",
            "v1.5-pride7.1",
            "v1.5.5-pride7.",
            "v1.5.5-pride7.1/..",
        ] {
            assert_eq!(order(tag), None, "{tag}");
        }
        assert!(order(PRIDE7_RELEASE).is_some());
    }

    #[test]
    fn pride7_update_downloads_only_from_its_releases_and_mirror() {
        for url in [
            "https://github.com/pride7/rustdesk/releases/download/v1.5.5-pride7.13/a-install.exe",
            "https://117.72.222.17/pride7/v1.5.5-pride7.13/a-install.exe",
        ] {
            assert_eq!(file_of_download(url), Some("a-install.exe"), "{url}");
        }
        for url in [
            "https://github.com/other/rustdesk/releases/download/v1.5.5-pride7.13/a.exe",
            "https://117.72.222.17/other/v1.5.5-pride7.13/a.exe",
            "https://117.72.222.17/pride7/latest/a.exe",
            "https://117.72.222.17/pride7/v1.5.5-pride7.13/../a.exe",
            "https://117.72.222.17/pride7/v1.5.5-pride7.13/a.exe?x",
        ] {
            assert_eq!(file_of_download(url), None, "{url}");
        }
    }
}
