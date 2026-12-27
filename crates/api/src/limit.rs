use std::collections::HashMap;
use std::net::{IpAddr, Ipv6Addr};
use std::sync::{Mutex, MutexGuard};

use chrono::{DateTime, Utc};

const WINDOW_SECS: i64 = 15 * 60;
const PER_PAIR: u32 = 5;
const PER_IP: u32 = 20;
const PER_EMAIL: u32 = 50;
const PER_ASK: u32 = 60;
const PER_MARK: u32 = 240;
const MAX_KEYS: usize = 100_000;

#[derive(Clone, PartialEq, Eq, Hash)]
enum Key {
    Pair(String, IpAddr),
    Ip(IpAddr),
    Email(String),
    Ask(IpAddr),
    Mark([u8; 32]),
}

impl Key {
    fn max(&self) -> u32 {
        match self {
            Key::Pair(..) => PER_PAIR,
            Key::Ip(_) => PER_IP,
            Key::Email(_) => PER_EMAIL,
            Key::Ask(_) => PER_ASK,
            Key::Mark(_) => PER_MARK,
        }
    }
}

#[derive(Default)]
struct Window {
    no: i64,
    tries: HashMap<Key, u32>,
}

#[derive(Default)]
pub struct Limiter(Mutex<Window>);

pub struct Booking {
    window: i64,
    keys: Vec<Key>,
}

impl Limiter {
    pub fn book(&self, email: &str, ip: IpAddr, with_code: bool, now: DateTime<Utc>) -> Result<Booking, u64> {
        let ip = network(ip);
        let mut keys = vec![Key::Pair(email.into(), ip), Key::Ip(ip)];
        if with_code {
            keys.push(Key::Email(email.into()));
        }
        self.book_all(keys, now)
    }

    pub fn book_ip(&self, ip: IpAddr, now: DateTime<Utc>) -> Result<Booking, u64> {
        self.book_all(vec![Key::Ip(network(ip))], now)
    }

    pub fn book_ask(&self, ip: IpAddr, now: DateTime<Utc>) -> Result<Booking, u64> {
        self.book_all(vec![Key::Ask(network(ip))], now)
    }

    pub fn book_mark(&self, hash: [u8; 32], now: DateTime<Utc>) -> Result<Booking, u64> {
        self.book_all(vec![Key::Mark(hash)], now)
    }

    fn book_all(&self, keys: Vec<Key>, now: DateTime<Utc>) -> Result<Booking, u64> {
        let no = now.timestamp().div_euclid(WINDOW_SECS);
        let mut window = self.window();
        if window.no != no {
            *window = Window { no, tries: HashMap::new() };
        }
        let used_up = |key: &Key| window.tries.get(key).is_some_and(|n| *n >= key.max());
        let crowded = window.tries.len() >= MAX_KEYS && !matches!(keys[..], [Key::Mark(_)]);
        if keys.iter().any(used_up) || crowded {
            return Err(((no + 1) * WINDOW_SECS - now.timestamp()) as u64);
        }
        for key in &keys {
            *window.tries.entry(key.clone()).or_default() += 1;
        }
        Ok(Booking { window: no, keys })
    }

    pub fn refund(&self, booking: Booking) {
        let mut window = self.window();
        if window.no != booking.window {
            return;
        }
        for key in booking.keys {
            if let Some(n) = window.tries.get_mut(&key) {
                *n -= 1;
                if *n == 0 {
                    window.tries.remove(&key);
                }
            }
        }
    }

    fn window(&self) -> MutexGuard<'_, Window> {
        self.0.lock().expect("unter der Sperre läuft nichts, was abbrechen kann")
    }
}

fn network(ip: IpAddr) -> IpAddr {
    match ip.to_canonical() {
        IpAddr::V6(v6) => Ipv6Addr::from_bits(v6.to_bits() & u128::MAX << 64).into(),
        v4 => v4,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const EMAIL: &str = "test@example.org";

    fn at(time: &str) -> DateTime<Utc> {
        format!("2026-12-09T{time}Z").parse().unwrap()
    }

    fn ip(n: u8) -> IpAddr {
        [203, 0, 113, n].into()
    }

    fn fail(limiter: &Limiter, email: &str, ip: IpAddr, times: usize) {
        for _ in 0..times {
            assert!(limiter.book(email, ip, true, at("12:00:00")).is_ok());
        }
    }

    #[test]
    fn five_per_email_and_ip() {
        let limiter = Limiter::default();
        fail(&limiter, EMAIL, ip(1), 5);
        assert_eq!(limiter.book(EMAIL, ip(1), true, at("12:06:00")).err(), Some(540));
        fail(&limiter, EMAIL, ip(2), 1);
        fail(&limiter, "andere@example.org", ip(1), 1);
        assert!(limiter.book(EMAIL, ip(1), true, at("12:15:00")).is_ok());
    }

    #[test]
    fn twenty_per_ip() {
        let limiter = Limiter::default();
        for n in 0..20 {
            fail(&limiter, &format!("{n}@example.org"), ip(1), 1);
        }
        assert!(limiter.book(EMAIL, ip(1), true, at("12:00:00")).is_err());
        fail(&limiter, EMAIL, ip(2), 1);
    }

    #[test]
    fn fifty_per_email_but_only_with_a_code() {
        let limiter = Limiter::default();
        for n in 0..10 {
            fail(&limiter, EMAIL, ip(n), 5);
        }
        assert!(limiter.book(EMAIL, ip(99), true, at("12:00:00")).is_err());
        for n in 100..160 {
            assert!(limiter.book(EMAIL, ip(n), false, at("12:00:00")).is_ok());
        }
        fail(&limiter, "andere@example.org", ip(99), 1);
    }

    #[test]
    fn success_gives_the_try_back() {
        let limiter = Limiter::default();
        fail(&limiter, EMAIL, ip(1), 4);
        for _ in 0..10 {
            let booking = limiter.book(EMAIL, ip(1), true, at("12:00:00")).ok().unwrap();
            limiter.refund(booking);
        }
        fail(&limiter, EMAIL, ip(1), 1);
        assert!(limiter.book(EMAIL, ip(1), true, at("12:00:00")).is_err());
    }

    #[test]
    fn each_mark_has_240_calls_of_its_own() {
        let limiter = Limiter::default();
        for _ in 0..240 {
            assert!(limiter.book_mark([1; 32], at("12:00:00")).is_ok());
        }
        assert_eq!(limiter.book_mark([1; 32], at("12:14:00")).err(), Some(60));
        assert!(limiter.book_mark([2; 32], at("12:14:00")).is_ok());
        assert!(limiter.book_mark([1; 32], at("12:15:00")).is_ok());
    }

    #[test]
    fn a_crowd_of_addresses_does_not_stop_a_pair() {
        let limiter = Limiter::default();
        let net = |n: u128| IpAddr::from(Ipv6Addr::from_bits(0x2001_0db8 << 96 | n << 64));
        for n in 0..MAX_KEYS as u128 {
            assert!(limiter.book_ip(net(n), at("12:00:00")).is_ok());
        }
        assert!(limiter.book_ip(net(MAX_KEYS as u128), at("12:00:00")).is_err());
        for _ in 0..PER_MARK {
            assert!(limiter.book_mark([1; 32], at("12:01:00")).is_ok());
        }
        assert!(limiter.book_mark([1; 32], at("12:01:00")).is_err());
    }

    #[test]
    fn late_refund_does_not_touch_the_next_window() {
        let limiter = Limiter::default();
        let old = limiter.book(EMAIL, ip(1), true, at("11:59:59")).ok().unwrap();
        fail(&limiter, EMAIL, ip(1), 5);
        limiter.refund(old);
        assert!(limiter.book(EMAIL, ip(1), true, at("12:00:00")).is_err());
    }

    #[test]
    fn ipv6_counts_per_64_and_mapped_ipv4_as_ipv4() {
        let limiter = Limiter::default();
        for n in 0..5 {
            fail(&limiter, EMAIL, format!("2001:db8:1:2::{n}").parse().unwrap(), 1);
        }
        assert!(limiter.book(EMAIL, "2001:db8:1:2:ffff::1".parse().unwrap(), true, at("12:00:00")).is_err());
        fail(&limiter, EMAIL, "2001:db8:1:3::1".parse().unwrap(), 1);

        fail(&limiter, EMAIL, "::ffff:203.0.113.7".parse().unwrap(), 5);
        assert!(limiter.book(EMAIL, ip(7), true, at("12:00:00")).is_err());
        fail(&limiter, EMAIL, ip(8), 1);
    }

    #[test]
    fn full_counter_locks_everyone_out_until_the_next_window() {
        let limiter = Limiter::default();
        for n in 0..33_334u32 {
            let ip = Ipv6Addr::from_bits(u128::from(n) << 64).into();
            assert!(limiter.book(&format!("{n}@example.org"), ip, true, at("12:00:00")).is_ok(), "{n}");
        }
        assert_eq!(limiter.book(EMAIL, ip(1), true, at("12:14:00")).err(), Some(60));
        assert!(limiter.book(EMAIL, ip(1), true, at("12:15:00")).is_ok());
    }
}
