// Command fixture builds a local, disposable Ethereum chain with chain ID 1 and serves it on
// loopback through a proxy that adds latency, counts traffic and injects provider faults.
//
// go-ethereum executes and proves everything. Keys are the publicly documented development keys
// derived from "test test test test test test test test test test test junk". Nothing leaves this process.
package main

import (
	"bytes"
	"context"
	"crypto/ecdsa"
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"log/slog"
	"math/big"
	"math/rand"
	"net/http"
	"os"
	"sort"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/ethereum/go-ethereum/common"
	"github.com/ethereum/go-ethereum/common/hexutil"
	"github.com/ethereum/go-ethereum/core/rawdb"
	"github.com/ethereum/go-ethereum/core/types"
	"github.com/ethereum/go-ethereum/crypto"
	"github.com/ethereum/go-ethereum/eth/ethconfig"
	"github.com/ethereum/go-ethereum/ethclient/simulated"
	glog "github.com/ethereum/go-ethereum/log"
	"github.com/ethereum/go-ethereum/node"
	"github.com/holiman/uint256"
)

var testKeys = []string{
	"ac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80",
	"59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d",
	"5de4111afa1a4b94908f83103eb1f1706367c2e68ca870fc3fb9a804cdab365a",
	"7c852118294e51e653712a81e05800f419141751be58f605c371e15141b007a6",
	"47e179ec197488593b187f80a00eb0da91f1b9d0b13f8733639f19c30a34926a",
}

var (
	usdc      = common.HexToAddress("0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48") // address only; the code is a stub
	forwarder = common.HexToAddress("0x00000000000000000000000000000000f0000001")
	reverter  = common.HexToAddress("0x00000000000000000000000000000000f0000002")
	vault     = common.HexToAddress("0x00000000000000000000000000000000f0000003")
	sink      = common.HexToAddress("0x00000000000000000000000000000000f0000004")
)

// Token stub. balanceOf(a) returns slot a. Anything else is transfer(to,value) with a Transfer log.
func tokenCode() []byte {
	topic := crypto.Keccak256([]byte("Transfer(address,address,uint256)"))
	body := common.FromHex("602435" + "3354" + "03" + "3355" + // slot[caller] = slot[caller] - v
		"600435" + "8054" + "602435" + "01" + "9055" + // slot[to] += v
		"602435" + "5f52" + "600435" + "33" + "7f" + common.Bytes2Hex(topic) + "60205fa3" + "60205ff3")
	head := common.FromHex("5f3560e01c6370a0823114" + "60ff" + "57")
	head[len(head)-2] = byte(len(head) + len(body))
	return append(append(head, body...), common.FromHex("5b600435545f5260205ff3")...)
}

type event struct {
	Block   uint64         `json:"block"`
	Account string         `json:"account"`
	Kind    string         `json:"kind"`
	Tx      common.Hash    `json:"tx"`
	Value   string         `json:"value"`
	Status  uint64         `json:"status"`
	Fee     string         `json:"fee"`
	addr    common.Address // account the event belongs to
}

type chain struct {
	sim    *simulated.Backend
	keys   []*ecdsa.PrivateKey
	addrs  []common.Address
	nonces map[common.Address]uint64
	signer types.Signer
	truth  []event
	queued []event
	height uint64
}

func must[T any](v T, err error) T {
	if err != nil {
		panic(err)
	}
	return v
}

func (c *chain) send(who int, to common.Address, value *big.Int, data []byte, gas uint64) common.Hash {
	a := c.addrs[who]
	tx := types.MustSignNewTx(c.keys[who], c.signer, &types.DynamicFeeTx{ChainID: big.NewInt(1), Nonce: c.nonces[a],
		GasTipCap: big.NewInt(1e9), GasFeeCap: big.NewInt(100e9), Gas: gas, To: &to, Value: value, Data: data})
	c.nonces[a]++
	if err := c.sim.Client().SendTransaction(context.Background(), tx); err != nil {
		panic(err)
	}
	return tx.Hash()
}

func (c *chain) note(who int, kind string, tx common.Hash, value *big.Int) {
	c.queued = append(c.queued, event{Account: names[who], Kind: kind, Tx: tx, Value: value.String(), addr: c.addrs[who]})
}

var names = []string{"user", "funder", "quiet", "delegated", "busy"}

func (c *chain) commit() {
	c.sim.Commit()
	c.height++
	for _, e := range c.queued {
		r := must(c.sim.Client().TransactionReceipt(context.Background(), e.Tx))
		if r.BlockNumber.Uint64() != c.height {
			panic("fixture transaction landed in the wrong block")
		}
		e.Block, e.Status = c.height, r.Status
		e.Fee = new(big.Int).Mul(r.EffectiveGasPrice, new(big.Int).SetUint64(r.GasUsed)).String()
		c.truth = append(c.truth, e)
	}
	c.queued = nil
}

func pad(a common.Address) []byte { return common.LeftPadBytes(a.Bytes(), 32) }
func num(v *big.Int) []byte       { return common.LeftPadBytes(v.Bytes(), 32) }

// step emits one event of the given kind for an account in the block under construction.
func (c *chain) step(who int, kind string, rng *rand.Rand) {
	v := new(big.Int).Mul(big.NewInt(int64(rng.Intn(90)+1)), big.NewInt(1e14))
	a := c.addrs[who]
	units := big.NewInt(int64(rng.Intn(900)+1) * 1e4)
	transfer := func(to common.Address) []byte {
		return append(append(common.FromHex("a9059cbb"), pad(to)...), num(units)...)
	}
	switch kind {
	case "eth_in":
		c.note(who, kind, c.send(1, a, v, nil, 60000), v)
	case "internal_in": // contract pays the account; no log and no top-level transfer exists
		c.note(who, kind, c.send(1, forwarder, v, pad(a), 90000), v)
	case "eth_out":
		c.note(who, kind, c.send(who, sink, v, nil, 21000), v)
	case "reverted_out":
		c.note(who, kind, c.send(who, reverter, v, nil, 40000), v)
	case "usdc_in":
		c.note(who, kind, c.send(1, usdc, new(big.Int), transfer(a), 120000), units)
	case "usdc_out":
		c.note(who, kind, c.send(who, usdc, new(big.Int), transfer(sink), 120000), units)
	}
}

func build(blocks uint64, port int, fillers int, dir string) *chain {
	c := &chain{nonces: map[common.Address]uint64{}, signer: types.LatestSignerForChainID(big.NewInt(1))}
	alloc := types.GenesisAlloc{
		usdc:      {Balance: new(big.Int), Code: tokenCode(), Storage: map[common.Hash]common.Hash{}},
		forwarder: {Balance: new(big.Int), Code: common.FromHex("5f5f5f5f345f355af100")},
		reverter:  {Balance: new(big.Int), Code: common.FromHex("5f5ffd")},
		// Accepts plain transfers. With calldata (to,value) it pays out, so its balance can fall without a nonce change.
		vault: {Balance: big.NewInt(5e18), Code: common.FromHex("36600557005b5f5f5f5f6020355f355af100")},
	}
	for _, k := range testKeys {
		key := must(crypto.HexToECDSA(k))
		addr := crypto.PubkeyToAddress(key.PublicKey)
		c.keys, c.addrs = append(c.keys, key), append(c.addrs, addr)
		alloc[addr] = types.Account{Balance: new(big.Int).Mul(big.NewInt(1000), big.NewInt(1e18))}
		alloc[usdc].Storage[common.BytesToHash(addr.Bytes())] = common.BigToHash(big.NewInt(1e15))
	}
	// Filler accounts deepen the state trie so account proofs are not trivially short.
	for i := range fillers {
		alloc[common.BytesToAddress(crypto.Keccak256(big.NewInt(int64(i)).Bytes()))] = types.Account{Balance: big.NewInt(1)}
	}
	c.sim = simulated.NewBackend(alloc, func(n *node.Config, e *ethconfig.Config) {
		cfg := *e.Genesis.Config
		cfg.ChainID, cfg.AmsterdamTime, cfg.BogotaTime = big.NewInt(1), nil, nil
		e.Genesis.Config, e.NoPruning, e.StateScheme, e.NetworkId = &cfg, true, rawdb.HashScheme, 1
		// Geth's freezer rescans an in-memory database for every block it moves, which stalls long chains.
		n.DataDir = dir
		n.HTTPHost, n.HTTPPort, n.HTTPModules = "127.0.0.1", port, []string{"eth"}
		n.BatchRequestLimit, n.BatchResponseMaxSize = 5000, 200_000_000
	})
	rng := rand.New(rand.NewSource(4024))
	plan := map[uint64][]func(){}
	at := func(b uint64, f func()) { plan[b] = append(plan[b], f) }
	kinds := []string{"eth_in", "internal_in", "usdc_in", "eth_out", "usdc_out", "reverted_out", "internal_in"}
	n := max(14, int(blocks/7200)*4)
	for i := range n {
		kind := kinds[i%len(kinds)]
		at(100+uint64(rng.Int63n(int64(blocks-100))), func() { c.step(0, kind, rng) })
	}
	// Adverse placements: two events in one block, adjacent blocks and both sides of an EIP-2935 window edge.
	at(blocks/2, func() { c.step(0, "eth_in", rng); c.step(0, "eth_out", rng) })
	at(blocks/2+1, func() { c.step(0, "internal_in", rng) })
	if blocks > 8300 {
		at(blocks-8191, func() { c.step(0, "eth_in", rng) })
		at(blocks-8190, func() { c.step(0, "internal_in", rng) })
	}
	at(blocks, func() { c.step(0, "eth_in", rng) })
	for i := range 500 {
		kind := []string{"eth_in", "eth_out", "internal_in"}[i%3]
		at(100+uint64(rng.Int63n(int64(blocks-100))), func() { c.step(4, kind, rng) })
	}
	// Negative controls: a contract and an EIP-7702 account lose and regain the same amount without a nonce change.
	pay := append(pad(sink), num(big.NewInt(1e18))...)
	at(blocks/3, func() {
		auth := must(types.SignSetCode(c.keys[3], types.SetCodeAuthorization{ChainID: *uint256.NewInt(1), Address: vault, Nonce: c.nonces[c.addrs[3]]}))
		c.nonces[c.addrs[3]]++
		tx := types.MustSignNewTx(c.keys[1], c.signer, &types.SetCodeTx{ChainID: uint256.NewInt(1), Nonce: c.nonces[c.addrs[1]], GasTipCap: uint256.NewInt(1e9),
			GasFeeCap: uint256.NewInt(100e9), Gas: 200000, To: sink, Value: new(uint256.Int), AuthList: []types.SetCodeAuthorization{auth}})
		c.nonces[c.addrs[1]]++
		if err := c.sim.Client().SendTransaction(context.Background(), tx); err != nil {
			panic(err)
		}
		c.note(3, "delegate", tx.Hash(), new(big.Int))
	})
	for _, target := range []common.Address{vault, c.addrs[3]} {
		at(blocks/3+40, func() { c.note(3, "hidden_out", c.send(1, target, new(big.Int), pay, 120000), big.NewInt(1e18)) })
		at(blocks/3+43, func() { c.note(3, "hidden_in", c.send(1, target, big.NewInt(1e18), nil, 60000), big.NewInt(1e18)) })
	}
	started := time.Now()
	for b := uint64(1); b <= blocks; b++ {
		for _, f := range plan[b] {
			f()
		}
		c.commit()
		if b%10000 == 0 {
			fmt.Fprintf(os.Stderr, "fixture block %d after %s\n", b, time.Since(started).Round(time.Second))
		}
	}
	return c
}

type proxy struct {
	target   string
	mu       sync.RWMutex
	delay    time.Duration
	fault    string
	pivot    uint64 // fault-specific block
	account  string
	logRange uint64
	requests, calls, sent, failed, seq,
	inflight, peak atomic.Int64
	head uint64
}

func (p *proxy) control(w http.ResponseWriter, r *http.Request) {
	q := r.URL.Query()
	p.mu.Lock()
	ms, _ := strconv.Atoi(q.Get("delay"))
	p.delay, p.fault, p.account = time.Duration(ms)*time.Millisecond, q.Get("fault"), strings.ToLower(q.Get("account"))
	p.pivot, _ = strconv.ParseUint(q.Get("pivot"), 10, 64)
	p.mu.Unlock()
	for _, v := range []*atomic.Int64{&p.requests, &p.calls, &p.sent, &p.failed, &p.seq, &p.peak} {
		v.Store(0)
	}
}

func (p *proxy) stats(w http.ResponseWriter, _ *http.Request) {
	json.NewEncoder(w).Encode(map[string]int64{"requests": p.requests.Load(), "calls": p.calls.Load(), "bytes": p.sent.Load(),
		"failed": p.failed.Load(), "peakInflight": p.peak.Load()})
}

type message struct {
	Version string            `json:"jsonrpc"`
	ID      json.RawMessage   `json:"id"`
	Method  string            `json:"method,omitempty"`
	Params  []json.RawMessage `json:"params,omitempty"`
	Result  json.RawMessage   `json:"result,omitempty"`
	Error   json.RawMessage   `json:"error,omitempty"`
}

func quantity(raw json.RawMessage) (uint64, bool) {
	var s string
	if json.Unmarshal(raw, &s) != nil {
		return 0, false
	}
	v, err := hexutil.DecodeUint64(s)
	return v, err == nil
}

// before rewrites requests for the "stale" fault and rejects those a real provider would not serve.
func (p *proxy) before(m *message, fault string) string {
	tagAt := map[string]int{"eth_getProof": 2, "eth_getBalance": 1, "eth_getTransactionCount": 1}
	i, stateful := tagAt[m.Method]
	if stateful && len(m.Params) > i {
		if n, ok := quantity(m.Params[i]); ok {
			if fault == "pruned" && n+128 < p.head {
				return "historical state is not available"
			}
			// Pretend the change at pivot has not happened, except at the head.
			if fault == "stale" && n >= p.pivot && n < p.head && strings.Contains(strings.ToLower(string(m.Params[0])), p.account) {
				m.Params[i], _ = json.Marshal(hexutil.EncodeUint64(p.pivot - 1))
			}
		}
	}
	if m.Method == "eth_getLogs" && len(m.Params) == 1 {
		var f struct{ FromBlock, ToBlock json.RawMessage }
		json.Unmarshal(m.Params[0], &f)
		from, _ := quantity(f.FromBlock)
		to, ok := quantity(f.ToBlock)
		if ok && to-from+1 > p.logRange {
			return "block range too large"
		}
	}
	return ""
}

// after corrupts responses.
func (p *proxy) after(method string, params []json.RawMessage, m *message, fault string) {
	edit := func(f func(map[string]any)) {
		var v map[string]any
		if json.Unmarshal(m.Result, &v) == nil && v != nil {
			f(v)
			m.Result, _ = json.Marshal(v)
		}
	}
	switch {
	case fault == "omit_logs" && method == "eth_getLogs":
		var v []json.RawMessage
		if json.Unmarshal(m.Result, &v) == nil && len(v) > 0 {
			m.Result, _ = json.Marshal(v[1:])
		}
	case fault == "tamper_balance" && method == "eth_getProof" && strings.Contains(strings.ToLower(string(params[0])), p.account):
		edit(func(v map[string]any) { v["balance"] = "0x1" })
	case fault == "tamper_node" && method == "eth_getProof" && strings.Contains(strings.ToLower(string(params[0])), p.account):
		edit(func(v map[string]any) {
			nodes := v["accountProof"].([]any)
			last := nodes[len(nodes)-1].(string)
			nodes[len(nodes)-1] = last[:len(last)-2] + map[bool]string{true: "00", false: "01"}[strings.HasSuffix(last, "01")]
		})
	case fault == "forged_hash" && method == "eth_getProof": // lie about an ancestor's block hash
		edit(func(v map[string]any) {
			for _, s := range v["storageProof"].([]any) {
				s.(map[string]any)["value"] = "0x1234"
			}
		})
	case fault == "forged_header" && method == "eth_getBlockByNumber": // honest head, altered ancestors
		if n, _ := quantity(params[0]); n < p.head {
			edit(func(v map[string]any) { v["gasUsed"] = "0x7" })
		}
	case fault == "omit_tx" && method == "eth_getBlockByNumber" && string(params[1]) == "true":
		edit(func(v map[string]any) {
			if t := v["transactions"].([]any); len(t) > 0 {
				v["transactions"] = t[1:]
			}
		})
	case fault == "omit_tx" && method == "eth_getBlockReceipts": // drop the matching receipt, so counts agree
		var v []json.RawMessage
		if json.Unmarshal(m.Result, &v) == nil && len(v) > 0 {
			m.Result, _ = json.Marshal(v[1:])
		}
	case fault == "forged_receipt" && method == "eth_getBlockReceipts": // report success as failure
		m.Result = bytes.ReplaceAll(m.Result, []byte(`"status":"0x1"`), []byte(`"status":"0x0"`))
	}
}

func (p *proxy) rpc(w http.ResponseWriter, r *http.Request) {
	n := p.inflight.Add(1)
	defer p.inflight.Add(-1)
	for old := p.peak.Load(); n > old && !p.peak.CompareAndSwap(old, n); old = p.peak.Load() {
	}
	p.mu.RLock()
	delay, fault := p.delay, p.fault
	p.mu.RUnlock()
	time.Sleep(delay)
	p.requests.Add(1)
	if fault == "flaky" && p.seq.Add(1)%7 == 0 {
		p.failed.Add(1)
		http.Error(w, "rate limited", http.StatusTooManyRequests)
		return
	}
	body := must(io.ReadAll(r.Body))
	batch := len(body) > 0 && body[0] == '['
	var in []message
	if batch {
		json.Unmarshal(body, &in)
	} else {
		in = make([]message, 1)
		json.Unmarshal(body, &in[0])
	}
	p.calls.Add(int64(len(in)))
	out := make([]message, len(in))
	var forward []message
	var slots []int
	for i := range in {
		if reason := p.before(&in[i], fault); reason != "" {
			e, _ := json.Marshal(map[string]any{"code": -32000, "message": reason})
			out[i] = message{Version: "2.0", ID: in[i].ID, Error: e}
			continue
		}
		forward, slots = append(forward, in[i]), append(slots, i)
	}
	if len(forward) > 0 {
		payload, _ := json.Marshal(forward)
		res := must(http.Post(p.target, "application/json", bytes.NewReader(payload)))
		var replies []message
		err := json.NewDecoder(res.Body).Decode(&replies)
		res.Body.Close()
		if err != nil || len(replies) != len(forward) {
			http.Error(w, "fixture upstream failure", http.StatusBadGateway)
			return
		}
		for k, i := range slots {
			if replies[k].Result == nil && replies[k].Error == nil {
				replies[k].Result = json.RawMessage("null")
			}
			p.after(in[i].Method, in[i].Params, &replies[k], fault)
			out[i] = replies[k]
		}
	}
	var reply []byte
	if batch {
		reply, _ = json.Marshal(out)
	} else {
		reply, _ = json.Marshal(out[0])
	}
	p.sent.Add(int64(len(reply)))
	w.Header().Set("Content-Type", "application/json")
	w.Write(reply)
}

func main() {
	blocks := flag.Uint64("blocks", 50400, "blocks to build; 50400 is seven days of 12-second slots")
	port := flag.Int("port", 18645, "loopback port; geth itself listens on port+1")
	fillers := flag.Int("accounts", 20000, "extra genesis accounts")
	logRange := flag.Uint64("log-range", 10000, "largest eth_getLogs range served")
	data := flag.String("data", "", "directory for a new chain database; default is a fresh temporary directory")
	flag.Parse()
	if *data == "" {
		*data = must(os.MkdirTemp("", "field-fixture-"))
	}
	glog.SetDefault(glog.NewLogger(slog.NewTextHandler(io.Discard, nil)))
	started := time.Now()
	c := build(*blocks, *port+1, *fillers, *data)
	head := must(c.sim.Client().HeaderByNumber(context.Background(), nil))
	sort.SliceStable(c.truth, func(i, j int) bool { return c.truth[i].Block < c.truth[j].Block })
	accounts := map[string]common.Address{"vault": vault}
	for i, n := range names {
		accounts[n] = c.addrs[i]
	}
	truth := must(json.Marshal(map[string]any{"head": head.Number.Uint64(), "headHash": head.Hash(), "accounts": accounts, "events": c.truth,
		"buildSeconds": int(time.Since(started).Seconds())}))
	p := &proxy{target: fmt.Sprintf("http://127.0.0.1:%d", *port+1), logRange: *logRange, head: head.Number.Uint64()}
	mux := http.NewServeMux()
	mux.HandleFunc("/", p.rpc)
	mux.HandleFunc("/control", p.control)
	mux.HandleFunc("/stats", p.stats)
	mux.HandleFunc("/truth", func(w http.ResponseWriter, _ *http.Request) { w.Write(truth) })
	fmt.Fprintf(os.Stderr, "ready: %d blocks in %s\n", *blocks, time.Since(started).Round(time.Second))
	panic(http.ListenAndServe(fmt.Sprintf("127.0.0.1:%d", *port), mux))
}
