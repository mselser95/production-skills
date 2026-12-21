use retrier::{retry_jittered, CallError, Jitter, Policy, RetryError, Sleeper};
use std::time::Duration;

struct Max(Vec<u64>);
impl Jitter for Max {
    fn below(&mut self, upper_ms: u64) -> u64 {
        self.0.push(upper_ms);
        upper_ms
    }
}
struct Rec(Vec<Duration>);
impl Sleeper for Rec {
    fn sleep(&mut self, d: Duration) {
        self.0.push(d);
    }
}

fn policy(n: u32) -> Policy {
    Policy { max_attempts: n, base: Duration::from_millis(100), cap: Duration::from_millis(1000) }
}

#[test]
fn bounds_double_until_the_cap() {
    let (mut j, mut s) = (Max(vec![]), Rec(vec![]));
    let r: Result<(), _> = retry_jittered(&policy(6), &mut j, &mut s, &mut |_| Err(CallError::Retryable { retry_after: None }));
    assert_eq!(r, Err(RetryError::Exhausted { attempts: 6 }));
    assert_eq!(j.0, vec![100, 200, 400, 800, 1000]);
    assert_eq!(s.0.len(), 5);
}

#[test]
fn fatal_stops_at_once() {
    let (mut j, mut s) = (Max(vec![]), Rec(vec![]));
    let r: Result<(), _> = retry_jittered(&policy(5), &mut j, &mut s, &mut |_| Err(CallError::Fatal("no".into())));
    assert_eq!(r, Err(RetryError::Fatal("no".into())));
    assert!(j.0.is_empty() && s.0.is_empty());
}

#[test]
fn retry_after_is_a_floor() {
    let (mut j, mut s) = (Max(vec![]), Rec(vec![]));
    let mut n = 0;
    let _ = retry_jittered(&policy(3), &mut j, &mut s, &mut |_| {
        n += 1;
        if n < 3 { Err(CallError::Retryable { retry_after: Some(Duration::from_secs(7)) }) } else { Ok(()) }
    });
    assert_eq!(s.0, vec![Duration::from_secs(7), Duration::from_secs(7)]);
    assert_eq!(j.0.len(), 2);
}

#[test]
fn invalid_policy() {
    let (mut j, mut s) = (Max(vec![]), Rec(vec![]));
    let p = Policy { max_attempts: 0, ..policy(1) };
    let r = retry_jittered(&p, &mut j, &mut s, &mut |_| -> Result<(), CallError> { panic!("must not run") });
    assert_eq!(r, Err(RetryError::InvalidPolicy));
}
