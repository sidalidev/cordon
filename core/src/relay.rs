//! Turns the phone's IP packets into ordinary sockets on this computer.
//!
//! The IP stack accepts every TCP connection and UDP flow the phone opens, whatever the
//! destination. Each one gets a socket of its own on this side, so the phone's traffic leaves the
//! computer like that of any other program: no routing change, no administrator rights, and
//! whatever tunnel or firewall the computer uses applies to the phone too.
//!
//! Nothing about the traffic is written anywhere. The only numbers kept are two byte counters.

use crate::{dns::Resolver, pipe::PacketPipe};
use ipstack::{IpStack, IpStackConfig, IpStackStream, IpStackTcpStream, IpStackUdpStream, TcpConfig};
use std::{
    io,
    net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr},
    pin::Pin,
    sync::{
        Arc,
        atomic::{AtomicU64, Ordering},
    },
    task::{Context, Poll},
    time::Duration,
};
use tokio::{
    io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt, ReadBuf},
    net::{TcpStream, UdpSocket},
    task::JoinSet,
    time::timeout,
};

/// Addresses inside the tunnel (docs/PROTOCOL.md, section 4). The phone takes `PHONE_*` and sends
/// its name lookups to `DNS_*`, which the relay answers through the computer's resolver.
pub const DNS_V4: Ipv4Addr = Ipv4Addr::new(10, 111, 222, 1);
pub const PHONE_V4: Ipv4Addr = Ipv4Addr::new(10, 111, 222, 2);
pub const DNS_V6: Ipv6Addr = Ipv6Addr::new(0xfd00, 0xc0d0, 0, 0, 0, 0, 0, 1);
pub const PHONE_V6: Ipv6Addr = Ipv6Addr::new(0xfd00, 0xc0d0, 0, 0, 0, 0, 0, 2);

/// An idle TCP connection is kept as long as a home router keeps it (RFC 5382 asks for 2 h 4 min).
const TCP_IDLE: Duration = Duration::from_secs(2 * 3600 + 4 * 60);
const UDP_IDLE: Duration = Duration::from_secs(120);
const DNS_IDLE: Duration = Duration::from_secs(5);
const CONNECT_TIMEOUT: Duration = Duration::from_secs(15);

/// Bytes in flight towards the phone and buffered from it, per connection.
const WINDOW: usize = 512 * 1024;
/// Bytes moved at a time between a connection and the phone: several packets' worth, so that
/// packets towards the phone are full.
const COPY: usize = 64 * 1024;

#[derive(Default)]
pub struct Counters {
    /// Bytes the phone sent to the network.
    pub up: AtomicU64,
    /// Bytes the phone received from the network.
    pub down: AtomicU64,
}

/// Runs until the pipe closes. Dropping the future ends every connection it carries.
pub async fn run(pipe: PacketPipe, mtu: u16, counters: Arc<Counters>, resolver: Arc<Resolver>) -> io::Result<()> {
    let mut tcp = TcpConfig::default();
    tcp.timeout = TCP_IDLE;
    tcp.max_unacked_bytes = WINDOW as u32;
    tcp.read_buffer_size = WINDOW;
    let mut config = IpStackConfig::default();
    config.mtu(mtu).map_err(io::Error::other)?;
    config.with_tcp_config(tcp).udp_timeout(UDP_IDLE);

    let mut stack = IpStack::new(config, pipe);
    let mut flows = JoinSet::new();
    loop {
        let Ok(stream) = stack.accept().await else {
            return Ok(());
        };
        while flows.try_join_next().is_some() {}
        match stream {
            IpStackStream::Tcp(phone) => {
                flows.spawn(tcp_flow(phone, counters.clone(), resolver.clone()));
            }
            IpStackStream::Udp(phone) => {
                flows.spawn(udp_flow(phone, counters.clone(), resolver.clone()));
            }
            // Ping and the rest would need raw sockets, so administrator rights. Not carried.
            IpStackStream::UnknownTransport(_) | IpStackStream::UnknownNetwork(_) => {}
        }
    }
}

/// Where a flow really goes, or `None` when it must not leave the tunnel.
fn destination(asked: SocketAddr, resolver: &Resolver) -> Option<SocketAddr> {
    // An IPv4 address written as IPv6 (::ffff:127.0.0.1) is judged as the IPv4 address it is, or
    // it would reach this computer's own services through the back door.
    let ip = asked.ip().to_canonical();
    let asked = SocketAddr::new(ip, asked.port());
    if ip == IpAddr::V4(DNS_V4) || ip == IpAddr::V6(DNS_V6) {
        return (asked.port() == 53).then(|| SocketAddr::new(resolver.address(), 53));
    }
    let local = match ip {
        IpAddr::V4(v4) => v4.is_loopback() || v4.is_unspecified() || v4.is_multicast() || v4.is_broadcast() || v4 == PHONE_V4,
        IpAddr::V6(v6) => v6.is_loopback() || v6.is_unspecified() || v6.is_multicast() || v6 == PHONE_V6,
    };
    (!local).then_some(asked)
}

async fn tcp_flow(phone: IpStackTcpStream, counters: Arc<Counters>, resolver: Arc<Resolver>) {
    let Some(target) = destination(phone.peer_addr(), &resolver) else {
        return;
    };
    let mut remote = match timeout(CONNECT_TIMEOUT, TcpStream::connect(target)).await {
        Ok(Ok(remote)) => remote,
        Ok(Err(error)) => return log::debug!("tcp {target}: {error}"),
        Err(_) => return log::debug!("tcp {target}: no answer"),
    };
    let _ = remote.set_nodelay(true);
    let mut phone = Counted { inner: phone, counters };
    let copied = tokio::io::copy_bidirectional_with_sizes(&mut phone, &mut remote, COPY, COPY).await;
    log::debug!("tcp {target}: done, {copied:?}");
    let _ = remote.shutdown().await;
    let _ = phone.shutdown().await;
}

async fn udp_flow(mut phone: IpStackUdpStream, counters: Arc<Counters>, resolver: Arc<Resolver>) {
    let Some(target) = destination(phone.peer_addr(), &resolver) else {
        return;
    };
    let socket = match udp_to(target) {
        Ok(socket) => socket,
        Err(error) => return log::debug!("udp {target}: {error}"),
    };
    let idle = if target.port() == 53 { DNS_IDLE } else { UDP_IDLE };
    let mut from_phone = vec![0u8; 65_536];
    let mut from_network = vec![0u8; 65_536];
    loop {
        tokio::select! {
            read = phone.read(&mut from_phone) => match read {
                Ok(len) if len > 0 => {
                    counters.up.fetch_add(len as u64, Ordering::Relaxed);
                    if socket.send(&from_phone[..len]).await.is_err() {
                        return;
                    }
                }
                _ => return,
            },
            received = socket.recv(&mut from_network) => match received {
                Ok(len) => {
                    counters.down.fetch_add(len as u64, Ordering::Relaxed);
                    if phone.write_all(&from_network[..len]).await.is_err() {
                        return;
                    }
                }
                Err(_) => return,
            },
            _ = tokio::time::sleep(idle) => return,
        }
    }
}

/// Counts what goes through a phone-side stream.
struct Counted<S> {
    inner: S,
    counters: Arc<Counters>,
}

impl<S: AsyncRead + Unpin> AsyncRead for Counted<S> {
    fn poll_read(mut self: Pin<&mut Self>, cx: &mut Context<'_>, buf: &mut ReadBuf<'_>) -> Poll<io::Result<()>> {
        let before = buf.filled().len();
        let result = Pin::new(&mut self.inner).poll_read(cx, buf);
        if let Poll::Ready(Ok(())) = result {
            self.counters.up.fetch_add((buf.filled().len() - before) as u64, Ordering::Relaxed);
        }
        result
    }
}

impl<S: AsyncWrite + Unpin> AsyncWrite for Counted<S> {
    fn poll_write(mut self: Pin<&mut Self>, cx: &mut Context<'_>, buf: &[u8]) -> Poll<io::Result<usize>> {
        let result = Pin::new(&mut self.inner).poll_write(cx, buf);
        if let Poll::Ready(Ok(len)) = result {
            self.counters.down.fetch_add(len as u64, Ordering::Relaxed);
        }
        result
    }

    fn poll_flush(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        Pin::new(&mut self.inner).poll_flush(cx)
    }

    fn poll_shutdown(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        Pin::new(&mut self.inner).poll_shutdown(cx)
    }
}

/// A UDP socket pointed at `target`. The system picks the local side: an explicit bind is
/// something a sandboxed app may only do with the right to accept connections, which this one
/// neither has nor needs.
fn udp_to(target: SocketAddr) -> io::Result<UdpSocket> {
    let socket = socket2::Socket::new(socket2::Domain::for_address(target), socket2::Type::DGRAM, Some(socket2::Protocol::UDP))?;
    socket.set_nonblocking(true)?;
    socket.connect(&target.into())?;
    UdpSocket::from_std(socket.into())
}

/// Whether this computer can reach the IPv6 Internet. Asking the system for a route sends
/// nothing: a UDP socket is only pointed at a public address.
pub fn has_ipv6() -> bool {
    let quad9 = Ipv6Addr::new(0x2620, 0xfe, 0, 0, 0, 0, 0, 0xfe);
    udp_to((quad9, 53).into()).is_ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn resolver() -> Resolver {
        Resolver::system()
    }

    #[test]
    fn name_lookups_go_to_the_computer_resolver() {
        let r = resolver();
        let got = destination((DNS_V4, 53).into(), &r).unwrap();
        assert_eq!(got, SocketAddr::new(r.address(), 53));
        assert_eq!(destination((DNS_V6, 53).into(), &r).unwrap().port(), 53);
    }

    #[test]
    fn the_tunnel_address_answers_nothing_else() {
        assert_eq!(destination((DNS_V4, 80).into(), &resolver()), None);
    }

    #[test]
    fn local_destinations_stay_in_the_tunnel() {
        let r = resolver();
        for address in [
            "127.0.0.1:80",
            "127.8.8.8:80",
            "0.0.0.0:80",
            "224.0.0.251:5353",
            "255.255.255.255:67",
            "10.111.222.2:80",
            "[::1]:80",
            "[::]:80",
            "[ff02::fb]:5353",
            "[fd00:c0d0::2]:80",
            "[::ffff:127.0.0.1]:80",
            "[::ffff:10.111.222.2]:80",
            "[::ffff:0.0.0.0]:80",
        ] {
            assert_eq!(destination(address.parse().unwrap(), &r), None, "{address}");
        }
    }

    #[test]
    fn everything_else_goes_where_it_asked() {
        let r = resolver();
        for address in ["9.9.9.9:443", "192.168.1.10:22", "[2620:fe::fe]:443"] {
            let asked: SocketAddr = address.parse().unwrap();
            assert_eq!(destination(asked, &r), Some(asked));
        }
        let mapped: SocketAddr = "[::ffff:9.9.9.9]:443".parse().unwrap();
        assert_eq!(destination(mapped, &r), Some("9.9.9.9:443".parse().unwrap()));
    }
}
