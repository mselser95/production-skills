use retrier::{retry, CallError, Policy, RetryError, Sleeper};
use std::time::Duration;

struct Rec(Vec<Duration>);
impl Sleeper for Rec {
    fn sleep(&mut self, d: Duration) {
        self.0.push(d);
    }
}

fn policy(n: u32) -> Policy {
    Policy { max_attempts: n, base: Duration::from_millis(100), cap: Duration::from_secs(5) }
}

#[test]
fn first_success_never_sleeps() {
    let mut s = Rec(vec![]);
    let r = retry(&policy(3), &mut s, &mut |a| Ok::<u32, CallError>(a));
    assert_eq!(r, Ok(1));
    assert!(s.0.is_empty());
}

#[test]
fn gives_up_after_max_attempts() {
    let mut s = Rec(vec![]);
    let mut calls = 0;
    let r: Result<(), RetryError> = retry(&policy(3), &mut s, &mut |_| {
        calls += 1;
        Err(CallError::Retryable { retry_after: None })
    });
    assert_eq!(r, Err(RetryError::Exhausted { attempts: 3 }));
    assert_eq!(calls, 3);
}
