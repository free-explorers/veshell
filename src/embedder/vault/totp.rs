//! One-time codes (RFC 6238), computed by the providers from what an entry
//! keeps: the secret never leaves them, only the code of the moment does.
//!
//! An entry keeps it as the managers write it: an `otpauth://totp/…`
//! address (KeePassXC's `otp` attribute, Bitwarden's `totp` field), its
//! algorithm, digits and period given or the defaults; or a secret alone, in
//! base32 (Bitwarden), spaces and case aside; or Steam's, `steam://SECRET`
//! (Bitwarden) or `encoder=steam` in the address (KeePassXC), five
//! characters of its own. To build: KeePassXC's former attributes
//! (`TOTP Seed`).

use std::sync::LazyLock;
use std::time::{SystemTime, UNIX_EPOCH};

use data_encoding::{Encoding, BASE32_NOPAD};
use ring::hmac;
use url::Url;
use zeroize::Zeroizing;

/// The characters of Steam's codes.
const STEAM: &[u8] = b"23456789BCDFGHJKMNPQRTVWXY";

/// What a code is written with.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Digits {
    Decimal(u32),
    /// Five of Steam's own characters ([STEAM]).
    Steam,
}

/// What computes an entry's codes; its secret is cleared once dropped.
pub struct Totp {
    secret: Zeroizing<Vec<u8>>,
    algorithm: hmac::Algorithm,
    digits: Digits,
    period: u64,
}

impl std::fmt::Debug for Totp {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter
            .debug_struct("Totp")
            .field("digits", &self.digits)
            .field("period", &self.period)
            .finish_non_exhaustive()
    }
}

impl Totp {
    /// What [kept] says, an address or a secret alone; none if it is
    /// neither (a counter's `hotp`, a secret that is not base32).
    pub fn parse(kept: &str) -> Option<Self> {
        let kept = kept.trim();
        let lower = kept.to_ascii_lowercase();
        if lower.starts_with("otpauth://") {
            Self::from_address(kept)
        } else if lower.starts_with("steam://") {
            let secret = &kept["steam://".len()..];
            Self::new(
                secret,
                hmac::HMAC_SHA1_FOR_LEGACY_USE_ONLY,
                Digits::Steam,
                30,
            )
        } else {
            Self::new(
                kept,
                hmac::HMAC_SHA1_FOR_LEGACY_USE_ONLY,
                Digits::Decimal(6),
                30,
            )
        }
    }

    fn from_address(address: &str) -> Option<Self> {
        let url = Url::parse(address).ok()?;
        if !url.host_str()?.eq_ignore_ascii_case("totp") {
            return None;
        }
        let mut secret = None;
        let mut algorithm = hmac::HMAC_SHA1_FOR_LEGACY_USE_ONLY;
        let mut digits = Digits::Decimal(6);
        let mut steam = false;
        let mut period = 30;
        for (key, value) in url.query_pairs() {
            match key.to_ascii_lowercase().as_str() {
                "secret" => secret = Some(Zeroizing::new(value.into_owned())),
                "algorithm" => {
                    algorithm = match value.to_ascii_uppercase().as_str() {
                        "SHA1" => hmac::HMAC_SHA1_FOR_LEGACY_USE_ONLY,
                        "SHA256" => hmac::HMAC_SHA256,
                        "SHA512" => hmac::HMAC_SHA512,
                        _ => return None,
                    }
                }
                "digits" => digits = Digits::Decimal(value.parse().ok()?),
                "period" => period = value.parse().ok()?,
                "encoder" => steam = value.eq_ignore_ascii_case("steam"),
                _ => {}
            }
        }
        if steam {
            digits = Digits::Steam;
        }
        Self::new(&secret?, algorithm, digits, period)
    }

    fn new(secret: &str, algorithm: hmac::Algorithm, digits: Digits, period: u64) -> Option<Self> {
        let digits_valid = match digits {
            Digits::Decimal(count) => (6..=10).contains(&count),
            Digits::Steam => true,
        };
        if !digits_valid || period == 0 {
            return None;
        }
        let normalized = Zeroizing::new(
            secret
                .chars()
                .filter(|character| !character.is_whitespace())
                .map(|character| character.to_ascii_uppercase())
                .collect::<String>(),
        );
        let secret = Zeroizing::new(
            secret_encoding()
                .decode(normalized.trim_end_matches('=').as_bytes())
                .ok()?,
        );
        if secret.is_empty() {
            return None;
        }
        Some(Self {
            secret,
            algorithm,
            digits,
            period,
        })
    }

    /// The code of the moment.
    pub fn now(&self) -> String {
        let seconds = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|since| since.as_secs())
            .unwrap_or_default();
        self.at(seconds)
    }

    /// The code at [seconds] since the epoch.
    pub fn at(&self, seconds: u64) -> String {
        let key = hmac::Key::new(self.algorithm, &self.secret);
        let tag = hmac::sign(&key, &(seconds / self.period).to_be_bytes());
        let hash = tag.as_ref();
        let offset = usize::from(hash[hash.len() - 1] & 0x0f);
        let mut value = u32::from_be_bytes([
            hash[offset] & 0x7f,
            hash[offset + 1],
            hash[offset + 2],
            hash[offset + 3],
        ]);
        match self.digits {
            Digits::Decimal(count) => {
                let code = u64::from(value) % 10u64.pow(count);
                format!("{code:0width$}", width = count as usize)
            }
            Digits::Steam => {
                let base = STEAM.len() as u32;
                (0..5)
                    .map(|_| {
                        let character = char::from(STEAM[(value % base) as usize]);
                        value /= base;
                        character
                    })
                    .collect()
            }
        }
    }
}

/// Base32 without padding, its last character's unused bits ignored as
/// other authenticators do: a secret of random characters may set them.
fn secret_encoding() -> &'static Encoding {
    static ENCODING: LazyLock<Encoding> = LazyLock::new(|| {
        let mut specification = BASE32_NOPAD.specification();
        specification.check_trailing_bits = false;
        specification
            .encoding()
            .expect("base32 is a valid encoding")
    });
    &ENCODING
}

#[cfg(test)]
mod tests {
    use super::*;

    // RFC 6238's secrets, in base32: "1234567890" repeated to the hash's
    // length.
    const SHA1: &str = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ";
    const SHA256: &str = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZA";
    const SHA512: &str = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNA";

    fn address(secret: &str, algorithm: &str) -> String {
        format!("otpauth://totp/Example:alice?secret={secret}&algorithm={algorithm}&digits=8")
    }

    #[test]
    fn rfc_6238_vectors() {
        let sha1 = Totp::parse(&address(SHA1, "SHA1")).unwrap();
        let sha256 = Totp::parse(&address(SHA256, "sha256")).unwrap();
        let sha512 = Totp::parse(&address(SHA512, "SHA512")).unwrap();
        for (seconds, codes) in [
            (59, ["94287082", "46119246", "90693936"]),
            (1111111109, ["07081804", "68084774", "25091201"]),
            (1234567890, ["89005924", "91819424", "93441116"]),
            (20000000000, ["65353130", "77737706", "47863826"]),
        ] {
            assert_eq!(sha1.at(seconds), codes[0], "SHA1 at {seconds}");
            assert_eq!(sha256.at(seconds), codes[1], "SHA256 at {seconds}");
            assert_eq!(sha512.at(seconds), codes[2], "SHA512 at {seconds}");
        }
    }

    #[test]
    fn a_secret_alone_has_the_defaults() {
        // Lower case, spaced, padded: as people copy them.
        for kept in [
            "gezd gnbv gy3t qojq gezd gnbv gy3t qojq",
            "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ====",
        ] {
            let totp = Totp::parse(kept).unwrap();
            assert_eq!(totp.at(59), "287082");
        }
    }

    #[test]
    fn the_unused_bits_of_a_secret_are_ignored() {
        // SHA256's secret ends on four unused bits: one of them set.
        let set = SHA256.replacen("GEZA", "GEZB", 1);
        let sha256 = Totp::parse(&address(SHA256, "SHA256")).unwrap();
        let totp = Totp::parse(&address(&set, "SHA256")).unwrap();
        assert_eq!(totp.at(59), sha256.at(59));
    }

    #[test]
    fn an_address_gives_its_period() {
        let totp = Totp::parse(&format!("otpauth://totp/x?secret={SHA1}&period=60")).unwrap();
        assert_eq!(totp.at(60), totp.at(119));
        assert_ne!(totp.at(59), totp.at(60));
    }

    #[test]
    fn steam_codes_are_five_characters_of_its_own() {
        let steam = Totp::parse(&format!("steam://{SHA1}")).unwrap();
        let keepassxc = Totp::parse(&format!(
            "otpauth://totp/Steam:a?secret={SHA1}&encoder=steam"
        ))
        .unwrap();
        // The same hash as RFC 6238's 287082, in Steam's characters.
        assert_eq!(steam.at(59), "PV9M4");
        assert_eq!(keepassxc.at(59), steam.at(59));
    }

    #[test]
    fn what_is_not_a_code_is_refused() {
        for kept in [
            "",
            "   ",
            "not base32!",
            "otpauth://hotp/x?secret=GEZDGNBV&counter=1",
            "otpauth://totp/x?algorithm=SHA1",
            "otpauth://totp/x?secret=GEZDGNBV&algorithm=MD5",
            "otpauth://totp/x?secret=GEZDGNBV&digits=0",
            "otpauth://totp/x?secret=GEZDGNBV&period=0",
        ] {
            assert!(Totp::parse(kept).is_none(), "{kept}");
        }
    }

    #[test]
    fn debug_shows_no_secret() {
        let shown = format!("{:?}", Totp::parse(SHA1).unwrap());
        assert!(!shown.contains("secret"), "{shown}");
    }
}
