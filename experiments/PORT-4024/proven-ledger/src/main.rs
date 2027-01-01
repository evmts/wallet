//! Complete, proof-checked ETH history for one account, starting from one trusted block hash.
//!
//! Field asks "which logs mention this address?" window by window. ETH transfers emit no log, so that
//! question has no complete answer. This asks "where did the account's proven state change?" instead.
//!
//! 1. EIP-2935 stores the previous 8191 block hashes in contract storage, so a verified header proves
//!    any header in that window. Chaining windows reaches older blocks without trusting the provider.
//! 2. A key-controlled account without code cannot lose ETH without raising its nonce. If (nonce, balance) is equal at both
//!    ends of an interval, nothing moved its ETH inside it, and the whole interval is skipped.
//! 3. Everything else is split until single blocks remain. Those blocks' transactions and receipts are
//!    checked against the header, and any part of the balance change they do not explain is reported.
//!
//! Several contract-internal movements in one block appear as one exact net row.
//!
//! Hashing, tries, header encoding and signature recovery come from alloy. No secrets are handled.
mod rpc;

use alloy_consensus::{BlockHeader, Header, Transaction as _, transaction::SignerRecoverable};
use alloy_primitives::{Address, B256, I256, KECCAK256_EMPTY, U256, address, keccak256};
use alloy_rpc_types_eth::{Block, EIP1186AccountProofResponse, Header as RpcHeader, TransactionReceipt};
use alloy_trie::{EMPTY_ROOT_HASH, Nibbles, TrieAccount, proof::verify_proof};
use rpc::{Call, Rpc};
use serde_json::{Value, json};
use std::collections::{BTreeMap, BTreeSet, HashMap};

const HISTORY: Address = address!("0x0000F90827F1C53a10cb7A02335B175320002935");
const HISTORY_CODE_HASH_INPUT: &str = "3373fffffffffffffffffffffffffffffffffffffffe14604657602036036042575f35600143038111604257611fff81430311604257611fff9006545f5260205ff35b5f5ffd5b5f35611fff60014303065500";
const WINDOW: u64 = 8191;

type Res<T> = Result<T, String>;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
struct State {
    nonce: u64,
    balance: U256,
    /// True for an account without code, whose balance cannot fall while its nonce stands still.
    plain: bool,
}

#[derive(PartialEq, Clone, Copy)]
enum Trust {
    /// Every value is proven against the trusted head.
    Proof,
    /// Same search over plain eth_getBalance reads. For comparison and for fully trusted endpoints.
    Provider,
}

fn hex(n: u64) -> String {
    format!("{n:#x}")
}

fn decode<T: serde::de::DeserializeOwned>(v: Value, what: &str) -> Res<T> {
    serde_json::from_value(v).map_err(|e| format!("malformed {what}: {e}"))
}

fn proven_account(root: B256, who: Address, p: &EIP1186AccountProofResponse) -> Res<TrieAccount> {
    let claimed = TrieAccount { nonce: p.nonce, balance: p.balance, storage_root: p.storage_hash, code_hash: p.code_hash };
    // Absent accounts come back as zeroes and need an exclusion proof.
    let absent = p.nonce == 0
        && p.balance.is_zero()
        && (p.code_hash == KECCAK256_EMPTY || p.code_hash.is_zero())
        && (p.storage_hash == EMPTY_ROOT_HASH || p.storage_hash.is_zero());
    let value = (!absent).then(|| alloy_rlp::encode(claimed));
    verify_proof(root, Nibbles::unpack(keccak256(who)), value, &p.account_proof).map_err(|_| format!("account proof rejected for {who}"))?;
    Ok(if absent { TrieAccount { code_hash: KECCAK256_EMPTY, storage_root: EMPTY_ROOT_HASH, ..claimed } } else { claimed })
}

struct Ledger {
    rpc: Rpc,
    who: Address,
    trust: Trust,
    arity: u64,
    history_code: B256,
    /// Verified headers by number.
    headers: HashMap<u64, Header>,
    /// Window anchors from the head backwards.
    anchors: Vec<u64>,
    states: BTreeMap<u64, State>,
    rounds: u32,
}

impl Ledger {
    fn anchor_for(&self, block: u64) -> u64 {
        *self.anchors.iter().rev().find(|a| **a > block).expect("anchors cover the range")
    }

    fn calls(&self, blocks: &[u64]) -> Vec<Call> {
        let mut out = vec![];
        if self.trust == Trust::Provider {
            for b in blocks {
                for method in ["eth_getBalance", "eth_getTransactionCount", "eth_getCode"] {
                    out.push((method, json!([self.who, hex(*b)])));
                }
            }
            return out;
        }
        let mut slots: BTreeMap<u64, Vec<U256>> = BTreeMap::new();
        for b in blocks {
            if !self.headers.contains_key(b) {
                out.push(("eth_getBlockByNumber", json!([hex(*b), false])));
                slots.entry(self.anchor_for(*b)).or_default().push(U256::from(b % WINDOW));
            }
            out.push(("eth_getProof", json!([self.who, [], hex(*b)])));
        }
        for (anchor, slots) in slots {
            // Geth accepts at most 1024 keys in one request.
            for part in slots.chunks(512) {
                out.push(("eth_getProof", json!([HISTORY, part, hex(anchor)])));
            }
        }
        out
    }

    /// Fetches everything in one parallel wave, then verifies newest first so each anchor is proven before use.
    fn load(&mut self, blocks: &[u64]) -> Res<()> {
        let calls = self.calls(blocks);
        let replies = self.rpc.wave(&calls)?;
        self.rounds += 1;
        if self.trust == Trust::Provider {
            for (b, r) in blocks.iter().zip(replies.chunks(3)) {
                let quantity = |v: &Value| decode::<U256>(v.clone(), "quantity");
                let code = r[2].as_str().ok_or("malformed code")?;
                self.states.insert(*b, State { balance: quantity(&r[0])?, nonce: quantity(&r[1])?.to(), plain: code == "0x" });
            }
            return Ok(());
        }
        let mut claimed = BTreeMap::new();
        let mut accounts = BTreeMap::new();
        let mut windows: BTreeMap<u64, Vec<EIP1186AccountProofResponse>> = BTreeMap::new();
        for ((method, params), reply) in calls.iter().zip(replies) {
            let at = |i: usize| u64::from_str_radix(&params[i].as_str().unwrap()[2..], 16).unwrap();
            if reply.is_null() {
                return Err(format!("provider returned nothing for {method} {params}"));
            }
            if *method == "eth_getBlockByNumber" {
                let header: RpcHeader = decode(reply, "header")?;
                claimed.insert(at(0), header.inner);
            } else {
                let proof: EIP1186AccountProofResponse = decode(reply, "proof")?;
                if params[1].as_array().unwrap().is_empty() {
                    accounts.insert(at(2), proof);
                } else {
                    windows.entry(at(2)).or_default().push(proof);
                }
            }
        }
        let mut order = blocks.to_vec();
        order.sort_unstable_by(|a, b| b.cmp(a));
        let mut proven_hashes: HashMap<u64, HashMap<U256, U256>> = HashMap::new();
        for b in order {
            if let Some(header) = claimed.remove(&b) {
                let anchor = self.anchor_for(b);
                if !proven_hashes.contains_key(&anchor) {
                    let root = self.headers.get(&anchor).ok_or("window anchor was not verified")?.state_root;
                    let mut table = HashMap::new();
                    for p in &windows[&anchor] {
                        let account = proven_account(root, HISTORY, p)?;
                        if account.code_hash != self.history_code {
                            return Err(format!("EIP-2935 is not active at block {anchor}"));
                        }
                        for s in &p.storage_proof {
                            let slot = s.key.as_b256();
                            let value = (!s.value.is_zero()).then(|| alloy_rlp::encode(s.value));
                            verify_proof(account.storage_root, Nibbles::unpack(keccak256(slot)), value, &s.proof)
                                .map_err(|_| format!("block hash proof rejected at {anchor}"))?;
                            table.insert(slot.into(), s.value);
                        }
                    }
                    proven_hashes.insert(anchor, table);
                }
                let expected = proven_hashes[&anchor].get(&U256::from(b % WINDOW)).ok_or("provider omitted a block hash proof")?;
                if header.number != b || U256::from_be_bytes(header.hash_slow().0) != *expected {
                    return Err(format!("header {b} does not match its proven hash"));
                }
                self.headers.insert(b, header);
            }
            let root = self.headers[&b].state_root;
            let a = proven_account(root, self.who, accounts.get(&b).ok_or("provider omitted an account proof")?)?;
            self.states.insert(b, State { nonce: a.nonce, balance: a.balance, plain: a.code_hash == KECCAK256_EMPTY });
        }
        Ok(())
    }

    /// Returns the changed blocks and the intervals where silence could not be proven.
    fn search(&mut self, from: u64, head: u64) -> Res<(BTreeSet<u64>, Vec<[u64; 2]>)> {
        let mut points: Vec<u64> = self.anchors.iter().copied().filter(|a| *a > from).collect();
        points.push(from);
        points.dedup();
        self.load(&points)?;
        points.reverse();
        debug_assert_eq!(points.last(), Some(&head));
        let mut open: Vec<(u64, u64)> = points.windows(2).map(|w| (w[0], w[1])).collect();
        let (mut changed, mut opaque) = (BTreeSet::new(), vec![]);
        while !open.is_empty() {
            let mut cuts = vec![];
            let mut split = vec![];
            for (lo, hi) in open.drain(..) {
                let (a, b) = (self.states[&lo], self.states[&hi]);
                if a == b {
                    if !a.plain {
                        opaque.push([lo + 1, hi]);
                    }
                } else if a.plain && b.plain && a.nonce == b.nonce && a.nonce > 0 && b.balance < a.balance {
                    return Err(format!("impossible state: balance fell without a nonce change in {lo}..{hi}"));
                } else if hi - lo == 1 {
                    changed.insert(hi);
                } else {
                    let parts = self.arity.min(hi - lo);
                    let mut edges = vec![lo];
                    edges.extend((1..parts).map(|i| lo + (hi - lo) * i / parts));
                    edges.push(hi);
                    cuts.extend_from_slice(&edges[1..edges.len() - 1]);
                    split.extend(edges.windows(2).map(|w| (w[0], w[1])));
                }
            }
            if !cuts.is_empty() {
                self.load(&cuts)?;
            }
            open = split;
        }
        opaque.sort_unstable();
        let mut merged: Vec<[u64; 2]> = vec![];
        for [lo, hi] in opaque {
            match merged.last_mut() {
                Some(last) if last[1] + 1 == lo => last[1] = hi,
                _ => merged.push([lo, hi]),
            }
        }
        Ok((changed, merged))
    }

    /// Whether a private key controls this address, which rule 2 needs. Code-free with a nonce above zero proves
    /// it. At nonce zero the address could be a CREATE2 target that is deployed, emptied and destroyed in one call.
    fn key_account(&self) -> bool {
        self.states.values().any(|s| s.plain && s.nonce > 0)
    }

    /// Explains each changed block from its transactions and receipts.
    fn explain(&mut self, changed: &BTreeSet<u64>) -> Res<Vec<Value>> {
        let calls: Vec<Call> = changed
            .iter()
            .flat_map(|b| [("eth_getBlockByNumber", json!([hex(*b), true])), ("eth_getBlockReceipts", json!([hex(*b)]))])
            .collect();
        let replies = self.rpc.wave(&calls)?;
        self.rounds += 1;
        let mut rows = vec![];
        for (number, pair) in changed.iter().zip(replies.chunks(2)) {
            let block: Block = decode(pair[0].clone(), "block")?;
            let receipts: Vec<TransactionReceipt> = decode(pair[1].clone(), "receipts")?;
            let txs: Vec<_> = block.transactions.into_transactions().map(|t| t.into_inner()).collect();
            let receipts: Vec<_> = receipts.into_iter().map(|r| r.into_primitives_receipt().inner).collect();
            if txs.len() != receipts.len() {
                return Err(format!("block {number} has a different number of transactions and receipts"));
            }
            let base_fee = match self.trust {
                Trust::Proof => {
                    let header = &self.headers[number];
                    if alloy_consensus::proofs::calculate_transaction_root(&txs) != header.transactions_root {
                        return Err(format!("transactions of block {number} do not match its header"));
                    }
                    if alloy_consensus::proofs::calculate_receipt_root(&receipts) != header.receipts_root {
                        return Err(format!("receipts of block {number} do not match its header"));
                    }
                    header.base_fee_per_gas()
                }
                Trust::Provider => block.header.base_fee_per_gas(),
            };
            let (before, after) = (self.states[&(number - 1)], self.states[number]);
            let delta = I256::from_raw(after.balance) - I256::from_raw(before.balance);
            let mut explained = I256::ZERO;
            let mut previous_gas = 0;
            let mut own = 0;
            for (tx, receipt) in txs.iter().zip(&receipts) {
                let gas = receipt.cumulative_gas_used() - previous_gas;
                previous_gas = receipt.cumulative_gas_used();
                let from = tx.recover_signer().map_err(|e| format!("bad signature in block {number}: {e}"))?;
                let (sent, received) = (from == self.who, tx.to() == Some(self.who));
                if !sent && !received {
                    continue;
                }
                let ok = receipt.status();
                let value = if ok { I256::from_raw(tx.value()) } else { I256::ZERO };
                // A blob transaction also burns blob gas. That part stays in the unexplained remainder.
                let fee = U256::from(gas) * U256::from(tx.effective_gas_price(base_fee));
                if received {
                    explained += value;
                }
                if sent {
                    own += 1;
                    explained -= value + I256::from_raw(fee);
                }
                if !sent && (!ok || tx.value().is_zero()) {
                    continue;
                }
                let kind = match (sent, ok, tx.value().is_zero()) {
                    (true, false, _) => "Transaction reverted",
                    (true, true, true) => "Contract call",
                    (true, true, false) => "ETH sent",
                    (false, ..) => "ETH received",
                };
                rows.push(json!({"block": number, "kind": kind, "tx": tx.tx_hash(), "from": from, "to": tx.to(),
                    "wei": tx.value().to_string(), "feeWei": sent.then(|| fee.to_string())}));
            }
            if after.nonce - before.nonce > own {
                rows.push(json!({"block": number, "kind": "Delegation signed by this account", "tx": null, "wei": "0"}));
            }
            let rest = delta - explained;
            if !rest.is_zero() {
                let kind = if rest.is_positive() { "ETH received inside a contract call or from the protocol" } else { "ETH spent inside a contract call" };
                rows.push(json!({"block": number, "kind": kind, "tx": null, "wei": rest.unsigned_abs().to_string(), "netWei": rest.to_string()}));
            }
        }
        Ok(rows)
    }
}

fn run() -> Res<()> {
    let mut opts: HashMap<String, String> = HashMap::new();
    let mut args = std::env::args().skip(1);
    while let Some(k) = args.next() {
        let name = k.strip_prefix("--").ok_or("usage: --rpc URL --account ADDRESS --head-hash HASH --head N --from N")?;
        opts.insert(name.into(), args.next().ok_or(format!("missing value for {k}"))?);
    }
    let need = |k: &str| opts.get(k).cloned().ok_or(format!("missing --{k}"));
    let number = |k: &str, default: Option<u64>| match opts.get(k) {
        Some(v) => v.parse().map_err(|_| format!("bad --{k}")),
        None => default.ok_or(format!("missing --{k}")),
    };
    let head = number("head", None)?;
    let from = number("from", None)?;
    if from >= head {
        return Err("--from must be below --head".into());
    }
    let trust = if opts.get("trust").is_some_and(|v| v == "provider") { Trust::Provider } else { Trust::Proof };
    let mut ledger = Ledger {
        rpc: Rpc::new(&need("rpc")?, number("batch", Some(1))? as usize, number("concurrency", Some(16))? as usize)?,
        who: need("account")?.parse().map_err(|_| "bad --account")?,
        trust,
        arity: number("arity", Some(2))?.max(2),
        history_code: keccak256(alloy_primitives::hex::decode(HISTORY_CODE_HASH_INPUT).unwrap()),
        headers: HashMap::new(),
        anchors: (0..).map_while(|i| head.checked_sub(i * WINDOW)).take_while(|a| *a > from).collect(),
        states: BTreeMap::new(),
        rounds: 0,
    };
    if trust == Trust::Proof {
        // The only trusted input. In Field this hash would come from ZEVM's consensus light client.
        let trusted: B256 = need("head-hash")?.parse().map_err(|_| "bad --head-hash")?;
        let reply = ledger.rpc.wave(&[("eth_getBlockByNumber", json!([hex(head), false]))])?.remove(0);
        ledger.rounds += 1;
        let header: RpcHeader = decode(reply, "head")?;
        if header.inner.number != head || header.inner.hash_slow() != trusted {
            return Err("head does not match the trusted hash".into());
        }
        ledger.headers.insert(head, header.inner);
    }
    let (changed, opaque) = ledger.search(from, head)?;
    let rows = ledger.explain(&changed)?;
    let end = ledger.states[&head];
    // Field knows which keys it generated, so it can pass this for a fresh account that never sent anything.
    let key_account = ledger.key_account() || opts.get("own-key").is_some_and(|v| v == "true");
    let out = json!({
        "account": ledger.who, "from": from + 1, "to": head,
        "trust": if trust == Trust::Proof { "proven against the head hash" } else { "provider" },
        // Complete means: every block in range that changed this account's ETH or nonce is listed.
        "complete": key_account && opaque.is_empty(), "keyAccount": key_account, "unprovenIntervals": opaque,
        "balanceWei": end.balance.to_string(), "nonce": end.nonce,
        "changedBlocks": changed, "rows": rows,
        "cost": {"rounds": ledger.rounds, "probes": ledger.states.len(), "requests": ledger.rpc.requests(), "retries": ledger.rpc.retries()},
    });
    println!("{out}");
    Ok(())
}

fn main() {
    if let Err(e) = run() {
        eprintln!("REFUSED {e}");
        std::process::exit(3);
    }
}
