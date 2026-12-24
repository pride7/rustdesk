// Not in upstream RustDesk. The signed list of packages that comes with every
// pride7 release, in upstream's format but with pride7's own key, so neither a
// changed download nor a changed mirror can install anything.
use super::{
    verify_update_metadata_with_options, ArtifactUrlPolicy, MetadataRequirements, TrustedUpdateKey,
    UpdateArtifactQuery, VerificationOptions, VerifiedUpdateArtifact, SIGNATURE_ALGORITHM,
};
use hbb_common::{anyhow::Context, bail, ResultType};
use serde_derive::Deserialize;

const TRUSTED_KEYS: &[TrustedUpdateKey] = &[TrustedUpdateKey {
    key_id: "pride7-2026",
    algorithm: SIGNATURE_ALGORITHM,
    public_key: [
        17, 46, 161, 97, 12, 27, 85, 24, 24, 25, 156, 173, 234, 193, 24, 210, 15, 101, 145, 136,
        151, 29, 29, 208, 245, 164, 253, 166, 3, 201, 62, 229,
    ],
}];

#[derive(Deserialize)]
struct Header {
    version: String,
    release_id: String,
}

/// The release tag and this computer's package, if the list is genuine.
pub(crate) fn verify_pride7_metadata(
    metadata: &[u8],
    signature: &[u8],
    releases_url: &str,
    artifact: UpdateArtifactQuery<'_>,
) -> ResultType<(String, VerifiedUpdateArtifact)> {
    verify_with_keys(metadata, signature, releases_url, artifact, TRUSTED_KEYS)
}

fn verify_with_keys(
    metadata: &[u8],
    signature: &[u8],
    releases_url: &str,
    artifact: UpdateArtifactQuery<'_>,
    trusted_keys: &[TrustedUpdateKey],
) -> ResultType<(String, VerifiedUpdateArtifact)> {
    // Read before the check, but only used if the signature covers these bytes.
    let header: Header =
        serde_json::from_slice(metadata).context("invalid update metadata JSON")?;
    if !header
        .release_id
        .starts_with(&format!("v{}-pride7.", header.version))
    {
        bail!("update metadata is not of a pride7 release");
    }
    let artifact = verify_update_metadata_with_options(
        metadata,
        signature,
        VerificationOptions {
            requirements: MetadataRequirements {
                expected_version: &header.version,
                expected_release_id: &header.release_id,
                artifact,
            },
            expected_package_id: "rustdesk-pride7",
            artifact_url_policy: ArtifactUrlPolicy::ExactPrefix(&format!(
                "{releases_url}/download/{}/",
                header.release_id
            )),
            trusted_keys,
        },
    )?;
    Ok((header.release_id, artifact))
}

#[cfg(test)]
mod tests {
    use super::*;
    use hbb_common::{
        base64::{engine::general_purpose::STANDARD, Engine as _},
        sodiumoxide::{self, crypto::sign},
    };
    use serde_json::json;

    const RELEASES: &str = "https://github.com/pride7/rustdesk/releases";
    const QUERY: UpdateArtifactQuery<'static> = UpdateArtifactQuery {
        platform: "windows",
        arch: "x86_64",
        format: "exe",
    };

    fn signed_list(tag: &str) -> (Vec<u8>, Vec<u8>, [u8; 32]) {
        sodiumoxide::init().unwrap();
        let metadata = serde_json::to_vec(&json!({
            "schema_version": 1, "app": "rustdesk", "package_id": "rustdesk-pride7",
            "version": "1.5.5", "release_id": tag, "published_at": "2026-12-24T00:00:00Z",
            "signature_key_id": "pride7-2026",
            "artifacts": [{
                "platform": "windows", "arch": "x86_64", "format": "exe",
                "url": format!("{RELEASES}/download/{tag}/a-install.exe"),
                "file_name": "a-install.exe", "size": 5, "sha256": "0".repeat(64),
            }],
        }))
        .unwrap();
        let (public_key, secret_key) = sign::gen_keypair();
        let signed = [b"RustDesk update metadata v1\n".as_slice(), &metadata].concat();
        let signature = serde_json::to_vec(&json!({
            "schema_version": 1, "algorithm": "ed25519", "key_id": "pride7-2026",
            "signature": STANDARD.encode(sign::sign_detached(&signed, &secret_key).to_bytes()),
        }))
        .unwrap();
        (metadata, signature, public_key.0)
    }

    #[test]
    fn pride7_update_accepts_only_its_own_signature() {
        let (metadata, signature, public_key) = signed_list("v1.5.5-pride7.13");
        let keys = [TrustedUpdateKey {
            key_id: "pride7-2026",
            algorithm: SIGNATURE_ALGORITHM,
            public_key,
        }];
        let (tag, artifact) =
            verify_with_keys(&metadata, &signature, RELEASES, QUERY, &keys).unwrap();
        assert_eq!(tag, "v1.5.5-pride7.13");
        assert!(artifact.url.ends_with("/v1.5.5-pride7.13/a-install.exe"));

        assert!(verify_pride7_metadata(&metadata, &signature, RELEASES, QUERY).is_err());
        let other_tag = String::from_utf8(metadata)
            .unwrap()
            .replace("pride7.13", "pride7.14");
        assert!(
            verify_with_keys(other_tag.as_bytes(), &signature, RELEASES, QUERY, &keys).is_err()
        );
    }
}
