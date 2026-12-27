//! Which name server this computer uses, so the phone asks the same one.
//!
//! The phone is told to use an address inside the tunnel for its name lookups. The relay sends
//! those questions to the computer's own resolver, read from `/etc/resolv.conf` (kept up to date
//! by the system on macOS and Linux). A phone plugged into a computer on a private network then
//! resolves the same names as that computer, with nothing to set up.

use std::{
    net::{IpAddr, Ipv4Addr},
    path::PathBuf,
    sync::Mutex,
    time::{Duration, Instant},
};

/// Used when the computer names no resolver at all: Quad9, a non-profit resolver.
const FALLBACK: IpAddr = IpAddr::V4(Ipv4Addr::new(9, 9, 9, 9));

/// The file is read again after this long, so a change of network is followed quickly.
const FRESH: Duration = Duration::from_secs(5);

pub struct Resolver {
    path: PathBuf,
    cached: Mutex<Option<(Instant, IpAddr)>>,
}

impl Resolver {
    pub fn system() -> Self {
        Self { path: PathBuf::from("/etc/resolv.conf"), cached: Mutex::new(None) }
    }

    pub fn address(&self) -> IpAddr {
        let mut cached = self.cached.lock().unwrap();
        if let Some((read_at, address)) = *cached {
            if read_at.elapsed() < FRESH {
                return address;
            }
        }
        let address = std::fs::read_to_string(&self.path).ok().and_then(|text| first_nameserver(&text)).unwrap_or(FALLBACK);
        *cached = Some((Instant::now(), address));
        address
    }
}

/// The first usable `nameserver` line. Link-local addresses are skipped: they cannot be reached
/// without naming an interface.
fn first_nameserver(text: &str) -> Option<IpAddr> {
    text.lines().find_map(|line| {
        let mut words = line.split_whitespace();
        if words.next()? != "nameserver" {
            return None;
        }
        let address: IpAddr = words.next()?.split('%').next()?.parse().ok()?;
        let link_local = match address {
            IpAddr::V4(v4) => v4.is_link_local(),
            IpAddr::V6(v6) => (v6.segments()[0] & 0xffc0) == 0xfe80,
        };
        (!link_local && !address.is_unspecified()).then_some(address)
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn takes_the_first_nameserver() {
        let text = "# comment\nsearch home.arpa\nnameserver 100.100.100.100\nnameserver 1.1.1.1\n";
        assert_eq!(first_nameserver(text), Some("100.100.100.100".parse().unwrap()));
    }

    #[test]
    fn skips_link_local_and_broken_lines() {
        let text = "nameserver fe80::1%en0\nnameserver not-an-address\nnameserver\nnameserver fd7a:115c:a1e0::53\n";
        assert_eq!(first_nameserver(text), Some("fd7a:115c:a1e0::53".parse().unwrap()));
    }

    #[test]
    fn an_empty_file_names_nobody() {
        assert_eq!(first_nameserver("search lan\n"), None);
    }

    #[test]
    fn a_missing_file_falls_back() {
        let resolver = Resolver { path: PathBuf::from("/nonexistent/resolv.conf"), cached: Mutex::new(None) };
        assert_eq!(resolver.address(), FALLBACK);
    }
}
