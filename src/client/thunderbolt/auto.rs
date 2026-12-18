use std::{
    env, fs, io,
    net::{IpAddr, Ipv4Addr},
    path::PathBuf,
    process::Command,
};

pub(crate) struct Profile {
    pub(super) host: String,
    pub(super) local: Ipv4Addr,
}

fn matched_host(config: &str, peer: Ipv4Addr) -> Option<&str> {
    let mut fields = config.split_whitespace();
    let ip = fields.next()?.parse::<Ipv4Addr>().ok()?;
    let host = fields.next()?;
    (ip == peer
        && fields.next().is_none()
        && !host.starts_with('-')
        && host
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"_.@-".contains(&b)))
    .then_some(host)
}

fn output(program: &str, args: &[&str]) -> io::Result<String> {
    let result = Command::new(program).args(args).output()?;
    if !result.status.success() {
        return Err(io::Error::other(format!("{program} failed")));
    }
    Ok(String::from_utf8_lossy(&result.stdout).into_owned())
}

fn bridge_device<'a>(ports: &str, route: &'a str) -> Option<&'a str> {
    let mut lines = ports.lines();
    lines.find(|line| line.trim() == "Hardware Port: Thunderbolt Bridge")?;
    let bridge = lines.next()?.strip_prefix("Device:")?.trim();
    let device = route
        .lines()
        .find_map(|line| line.trim().strip_prefix("interface:"))?
        .trim();
    (!device.is_empty() && device == bridge).then_some(device)
}

pub(crate) fn lookup(peer: Ipv4Addr, local: IpAddr) -> io::Result<Option<Profile>> {
    let (IpAddr::V4(local), Some(home)) = (local, env::var_os("HOME")) else {
        return Ok(None);
    };
    let path = PathBuf::from(home).join(".local/share/rustdesk-dev/thunderbolt/nv5/auto-peer");
    let config = match fs::read_to_string(path) {
        Ok(s) => s,
        Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(None),
        Err(e) => return Err(e),
    };
    let Some(host) = matched_host(&config, peer) else {
        return Ok(None);
    };
    let ports = output("/usr/sbin/networksetup", &["-listallhardwareports"])?;
    let route = output("/sbin/route", &["-n", "get", "-inet", &peer.to_string()])?;
    let Some(device) = bridge_device(&ports, &route) else {
        return Ok(None);
    };
    // Check the established RustDesk socket, not just the current route.
    let address = output("/usr/sbin/ipconfig", &["getifaddr", device])?;
    Ok((address.trim().parse() == Ok(local)).then(|| Profile {
        host: host.to_owned(),
        local,
    }))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn single_explicit_peer_only() {
        let peer = Ipv4Addr::new(192, 0, 2, 2);
        assert_eq!(matched_host("192.0.2.2 mini\n", peer), Some("mini"));
        for invalid in [
            "",
            "192.0.2.3 mini",
            "192.0.2.2 -oX",
            "192.0.2.2 a;b",
            "192.0.2.2 a b",
        ] {
            assert_eq!(matched_host(invalid, peer), None);
        }
    }

    #[test]
    fn require_actual_thunderbolt_route() {
        let ports = "Hardware Port: Wi-Fi\nDevice: en1\n\nHardware Port: Thunderbolt Bridge\nDevice: bridge1\n";
        assert_eq!(
            bridge_device(ports, "  interface: bridge1\n"),
            Some("bridge1")
        );
        assert_eq!(bridge_device(ports, "interface: en1"), None);
        assert_eq!(bridge_device(ports, "interface: bridge0"), None);
        assert_eq!(bridge_device("", "interface: bridge1"), None);
    }
}
