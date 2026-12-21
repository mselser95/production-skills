pub struct Window {
    bytes: HashMap<Key, u32>, // per-key bytes in the current window
}

impl Window {
    pub fn add(&mut self, key: Key, n: u64) {
        let c = self.bytes.entry(key).or_insert(0);
        *c = c.wrapping_add(n as u32); // release build: wraps, no panic
    }
    pub fn over_limit(&self, key: &Key, limit: u32) -> bool {
        self.bytes.get(key).map_or(false, |c| *c > limit)
    }
}
