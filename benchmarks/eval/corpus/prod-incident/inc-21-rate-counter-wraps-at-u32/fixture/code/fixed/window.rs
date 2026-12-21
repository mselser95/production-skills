pub struct Window {
    bytes: HashMap<Key, u64>, // per-key bytes in the current window
}

impl Window {
    pub fn add(&mut self, key: Key, n: u64) {
        let c = self.bytes.entry(key).or_insert(0);
        *c = c.saturating_add(n);
    }
    pub fn over_limit(&self, key: &Key, limit: u64) -> bool {
        self.bytes.get(key).map_or(false, |c| *c > limit)
    }
}
