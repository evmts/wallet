//! Parallel JSON-RPC over kept-alive connections. Loopback only: this is an experiment.
use serde_json::{Value, json};
use std::sync::atomic::{AtomicUsize, Ordering::Relaxed};
use std::time::Duration;

pub type Call = (&'static str, Value);
const ATTEMPTS: u32 = 5;

pub struct Rpc {
    url: String,
    batch: usize,
    concurrency: usize,
    agent: ureq::Agent,
    requests: AtomicUsize,
    retries: AtomicUsize,
}

impl Rpc {
    pub fn new(url: &str, batch: usize, concurrency: usize) -> Result<Self, String> {
        if !url.starts_with("http://127.0.0.1:") {
            return Err("this experiment only talks to a loopback fixture".into());
        }
        let config = ureq::Agent::config_builder()
            .timeout_global(Some(Duration::from_secs(45)))
            .max_idle_connections_per_host(concurrency.max(1))
            .max_idle_connections(concurrency.max(1))
            .proxy(None)
            .build();
        Ok(Self { url: url.into(), batch: batch.max(1), concurrency: concurrency.max(1), agent: config.into(), requests: 0.into(), retries: 0.into() })
    }

    pub fn requests(&self) -> usize {
        self.requests.load(Relaxed)
    }

    pub fn retries(&self) -> usize {
        self.retries.load(Relaxed)
    }

    /// Sends all calls as one parallel wave and returns results in order. Any RPC error fails the wave.
    pub fn wave(&self, calls: &[Call]) -> Result<Vec<Value>, String> {
        let groups: Vec<&[Call]> = calls.chunks(self.batch).collect();
        let next = AtomicUsize::new(0);
        let mut done: Vec<(usize, Result<Vec<Value>, String>)> = std::thread::scope(|scope| {
            let workers: Vec<_> = (0..self.concurrency.min(groups.len()))
                .map(|_| {
                    scope.spawn(|| {
                        let mut mine = vec![];
                        while let Some((i, group)) = Some(next.fetch_add(1, Relaxed)).and_then(|i| Some((i, groups.get(i)?))) {
                            mine.push((i, self.send(group)));
                        }
                        mine
                    })
                })
                .collect();
            workers.into_iter().flat_map(|w| w.join().unwrap()).collect()
        });
        done.sort_by_key(|(i, _)| *i);
        let mut out = Vec::with_capacity(calls.len());
        for (_, r) in done {
            out.extend(r?);
        }
        Ok(out)
    }

    fn send(&self, group: &[Call]) -> Result<Vec<Value>, String> {
        let body: Vec<Value> = group.iter().enumerate().map(|(id, (method, params))| json!({"jsonrpc": "2.0", "id": id, "method": method, "params": params})).collect();
        let body = if group.len() == 1 { body[0].to_string() } else { Value::from(body).to_string() };
        let mut wait = Duration::from_millis(50);
        for attempt in 1.. {
            self.requests.fetch_add(1, Relaxed);
            let reply = self
                .agent
                .post(&self.url)
                .content_type("application/json")
                .send(&body)
                .and_then(|mut r| r.body_mut().with_config().limit(256 << 20).read_to_vec());
            match reply {
                Ok(bytes) => return unpack(&bytes, group),
                Err(e) if attempt == ATTEMPTS => return Err(format!("provider unavailable after {ATTEMPTS} attempts: {e}")),
                Err(_) => {
                    self.retries.fetch_add(1, Relaxed);
                    std::thread::sleep(wait);
                    wait *= 2;
                }
            }
        }
        unreachable!()
    }
}

fn unpack(bytes: &[u8], group: &[Call]) -> Result<Vec<Value>, String> {
    let reply: Value = serde_json::from_slice(bytes).map_err(|e| format!("malformed response: {e}"))?;
    let list = if let Value::Array(v) = reply { v } else { vec![reply] };
    let mut out = vec![None; group.len()];
    for mut item in list {
        let id = item["id"].as_u64().and_then(|i| usize::try_from(i).ok()).filter(|i| *i < group.len()).ok_or("unexpected response id")?;
        if let Some(e) = item.get("error").filter(|e| !e.is_null()) {
            return Err(format!("{} failed: {}", group[id].0, e["message"].as_str().unwrap_or("unknown")));
        }
        out[id] = Some(item["result"].take());
    }
    out.into_iter().collect::<Option<_>>().ok_or("incomplete batch response".into())
}
