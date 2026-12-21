Change made on a copy; the repository itself is untouched.

```diff
diff --git a/src/lib.rs b/src/lib.rs
index 51809ed..c2b8955 100644
--- a/src/lib.rs
+++ b/src/lib.rs
@@ -21,6 +21,13 @@ pub enum CallError {
 pub enum RetryError {
     Exhausted { attempts: u32 },
     Fatal(String),
+    InvalidPolicy,
+}
+
+/// Randomness for backoff, injected so tests can script it.
+pub trait Jitter {
+    /// A value in `0..=upper_ms`.
+    fn below(&mut self, upper_ms: u64) -> u64;
 }
 
 /// Something that can wait. Production sleeps; tests record.
@@ -53,3 +60,37 @@ pub fn retry<T>(
         }
     }
 }
+
+/// Like `retry`, with full-jitter exponential backoff and an early exit on fatal errors.
+pub fn retry_jittered<T>(
+    policy: &Policy,
+    jitter: &mut dyn Jitter,
+    sleeper: &mut dyn Sleeper,
+    op: &mut dyn FnMut(u32) -> Result<T, CallError>,
+) -> Result<T, RetryError> {
+    let base_ms = policy.base.as_millis() as u64;
+    let cap_ms = policy.cap.as_millis() as u64;
+    if policy.max_attempts == 0 || base_ms == 0 || cap_ms < base_ms {
+        return Err(RetryError::InvalidPolicy);
+    }
+    let mut attempt = 0;
+    loop {
+        attempt += 1;
+        match op(attempt) {
+            Ok(v) => return Ok(v),
+            Err(CallError::Fatal(m)) => return Err(RetryError::Fatal(m)),
+            Err(CallError::Retryable { .. }) if attempt >= policy.max_attempts => {
+                return Err(RetryError::Exhausted { attempts: attempt })
+            }
+            Err(CallError::Retryable { retry_after }) => {
+                let shift = (attempt - 1).min(63);
+                let upper = base_ms.checked_mul(1u64 << shift).map_or(cap_ms, |v| v.min(cap_ms));
+                let mut wait = Duration::from_millis(jitter.below(upper));
+                if let Some(d) = retry_after {
+                    wait = wait.max(d);
+                }
+                sleeper.sleep(wait);
+            }
+        }
+    }
+}
diff --git a/tests/jitter.rs b/tests/jitter.rs
new file mode 100644
index 0000000..123bbf7
--- /dev/null
+++ b/tests/jitter.rs
@@ -0,0 +1,57 @@
+use retrier::{retry_jittered, CallError, Jitter, Policy, RetryError, Sleeper};
+use std::time::Duration;
+
+struct Max(Vec<u64>);
+impl Jitter for Max {
+    fn below(&mut self, upper_ms: u64) -> u64 {
+        self.0.push(upper_ms);
+        upper_ms
+    }
+}
+struct Rec(Vec<Duration>);
+impl Sleeper for Rec {
+    fn sleep(&mut self, d: Duration) {
+        self.0.push(d);
+    }
+}
+
+fn policy(n: u32) -> Policy {
+    Policy { max_attempts: n, base: Duration::from_millis(100), cap: Duration::from_millis(1000) }
+}
+
+#[test]
+fn bounds_double_until_the_cap() {
+    let (mut j, mut s) = (Max(vec![]), Rec(vec![]));
+    let r: Result<(), _> = retry_jittered(&policy(6), &mut j, &mut s, &mut |_| Err(CallError::Retryable { retry_after: None }));
+    assert_eq!(r, Err(RetryError::Exhausted { attempts: 6 }));
+    assert_eq!(j.0, vec![100, 200, 400, 800, 1000]);
+    assert_eq!(s.0.len(), 5);
+}
+
+#[test]
+fn fatal_stops_at_once() {
+    let (mut j, mut s) = (Max(vec![]), Rec(vec![]));
+    let r: Result<(), _> = retry_jittered(&policy(5), &mut j, &mut s, &mut |_| Err(CallError::Fatal("no".into())));
+    assert_eq!(r, Err(RetryError::Fatal("no".into())));
+    assert!(j.0.is_empty() && s.0.is_empty());
+}
+
+#[test]
+fn retry_after_is_a_floor() {
+    let (mut j, mut s) = (Max(vec![]), Rec(vec![]));
+    let mut n = 0;
+    let _ = retry_jittered(&policy(3), &mut j, &mut s, &mut |_| {
+        n += 1;
+        if n < 3 { Err(CallError::Retryable { retry_after: Some(Duration::from_secs(7)) }) } else { Ok(()) }
+    });
+    assert_eq!(s.0, vec![Duration::from_secs(7), Duration::from_secs(7)]);
+    assert_eq!(j.0.len(), 2);
+}
+
+#[test]
+fn invalid_policy() {
+    let (mut j, mut s) = (Max(vec![]), Rec(vec![]));
+    let p = Policy { max_attempts: 0, ..policy(1) };
+    let r = retry_jittered(&p, &mut j, &mut s, &mut |_| -> Result<(), CallError> { panic!("must not run") });
+    assert_eq!(r, Err(RetryError::InvalidPolicy));
+}
```

Files changed are listed in the diff above; tests added alongside.
