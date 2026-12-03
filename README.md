# mini-amm

A minimal **constant-product automated market maker** (the Uniswap V2 idea) for **one pair of ERC-20 tokens**,
written in Solidity `^0.8.20` with OpenZeppelin v5 and tested with Foundry.

The contract is also its own LP token (`MiniAMM` inherits OpenZeppelin `ERC20`): whoever adds liquidity receives
`MLP` shares and earns the 0.3 % fee of every trade.

```
reserveA × reserveB = k          (k never decreases)
```

## Features

- `addLiquidity` / `removeLiquidity` with slippage guards (`minShares`, `minAmountA/B`)
- `swap` (exact input) with `minAmountOut` guard and a free `to` recipient
- pure helpers `quote`, `getAmountOut`, `getAmountIn`
- `sync()` / `skim(to)` for tokens that are donated straight to the pool
- 1000 LP shares are locked forever at the first deposit (`MINIMUM_LIQUIDITY`)
- reserves are tracked **internally**, never read from `balanceOf`

## How it differs from Uniswap V2 (honestly)

| | Uniswap V2 | mini-amm |
|---|---|---|
| Pairs | factory creates any number of pairs | **one pool**, one pair, fixed in the constructor |
| Flash swaps | yes | **no** |
| Price oracle (TWAP) | yes (cumulative prices) | **no** |
| Protocol fee switch | yes | no |
| Swap interface | `swap(out0, out1, to, data)` after tokens were pushed | `swap(tokenIn, amountIn, minAmountOut, to)` pulls tokens itself |
| Router / deadline | separate router contract | none (slippage guard only) |

## Derivation of `getAmountOut`

Let `x = reserveIn`, `y = reserveOut`, `a = amountIn`, `f = 997/1000` (the part of the input that is *not* taken as fee).
Only `a·f` enters the curve; the fee `a·(1−f)` stays in the pool and grows `k`.

1. Invariant before and after the trade: `x · y = (x + a·f) · (y − out)`
2. Divide by `(x + a·f)`: `y − out = x·y / (x + a·f)`
3. Isolate `out`: `out = y − x·y / (x + a·f)`
4. Common denominator: `out = y·(x + a·f) / (x + a·f) − x·y / (x + a·f) = y·a·f / (x + a·f)`
5. Multiply numerator and denominator by 1000 to stay in integers (`f = 997/1000`):

```
out = (a · 997 · y) / (x · 1000 + a · 997)          // integer division → rounds DOWN, in favour of the pool
```

Check: `a=100, x=y=1000` → `99 700 000 / 1 099 700 = 90`.
Because `out < y` always holds (the denominator is bigger than `a·997`), the pool can never be emptied by a single swap.

`getAmountIn` is the same equation solved for `a`, with `+ 1` at the end to round **up** (also in favour of the pool).

## Price impact

![price impact](docs/price-impact.svg)

For a pool with 1 000 000 / 1 000 000 tokens (numbers computed with the contract formula):

| Trade size (% of reserve) | Tokens in | Tokens out | Average price worse than spot by |
|---|---|---|---|
| 0.1 % | 1 000 | 996 | 0.40 % |
| 1 % | 10 000 | 9 871 | 1.31 % |
| 10 % | 100 000 | 90 661 | 10.30 % |
| 50 % | 500 000 | 332 665 | 50.30 % |
| 100 % | 1 000 000 | 499 248 | 100.30 % |

Small trades cost roughly the 0.3 % fee. A trade equal to 10 % of the reserve already costs about 10 %, and the
**pool price after the trade** moves even faster (roughly with the square of `1 + size/reserve`). The curve never
lets you drain the pool, you just pay an ever worse price: this is the slippage that `minAmountOut` protects against.

## Security model

| Threat | What it is | How it is handled here |
|---|---|---|
| **Slippage** | The price moves between sending a transaction and its inclusion (other trades, or a deliberate front-run). | Every entry point takes a minimum (`minShares`, `minAmountA/B`, `minAmountOut`) and reverts if the pool would give less. |
| **Re-entrancy** | A token with callbacks (ERC-777 style hooks) calls back into the pool while it is half-way through an operation and trades at a stale price. | `nonReentrant` on every state-changing function **and** checks → effects → interactions: reserves and shares are updated *before* any token moves. Tests with a malicious callback token prove the whole transaction reverts. |
| **Share-inflation attack** | The first depositor deposits 1 wei, donates a huge amount directly to the pool and makes one share worth so much that later depositors get 0 shares because of rounding. | The first deposit must exceed `MINIMUM_LIQUIDITY` (1000) shares, and 1000 shares are minted to `DEAD` forever, so the share price can never be manipulated to an extreme. Reserves are internal accounting, so a direct donation cannot even change the exchange rate. |
| **Price manipulation by donation** | Sending tokens to the pool address to change the price. | Price is computed from `reserveA/reserveB`, not from `balanceOf`. Donations are ignored until somebody calls `sync()` (or taken out via `skim`). |
| **Rounding drain** | Many tiny operations that round in the user's favour slowly bleed the pool. | Every division rounds down against the user (`getAmountOut`, shares minted, amounts withdrawn); `getAmountIn` rounds up. Multiplication always happens before division. Fuzz tests check that deposit+withdraw never returns more than was paid. |
| **Taking more than needed** | `addLiquidity` pulling the *desired* amounts and burning the excess. | Only the *used* (ratio-preserving) amounts are pulled; the rest stays with the caller. |

## Known limitations

- **Fee-on-transfer tokens are not supported**: the pool credits `amountIn`, but would receive less.
- **Rebasing tokens are not supported** (balances change without transfers; use `sync`/`skim` at your own risk).
- Tokens with callbacks are *tolerated* (re-entrancy is blocked) but not recommended.
- **No sandwich-attack protection** except the caller-supplied `minAmountOut`. Choose it sensibly.
- No deadline parameter, no oracle, no flash swaps, no admin/fee switch.
- Not audited. Educational project.

## Project layout

```
src/MiniAMM.sol                 the contract (NatSpec on every public function)
test/MiniAMM.t.sol              unit + fuzz tests
test/MiniAMM.invariant.t.sol    invariant tests (k never decreases)
test/MiniAMMTWAP.t.sol          oracle tests
test/UniswapParity.t.sol        parity with the Uniswap V2 formula
src/extras/MiniAMMTWAP.sol      pool + TWAP oracle (star task)
script/Deploy.s.sol             Sepolia deployment script
frontend/index.html             minimal web UI
test/Mocks.sol                  test tokens, incl. a malicious callback token
docs/price-impact.svg           diagram
```

## Run it

```bash
curl -L https://foundry.paradigm.xyz | bash && foundryup      # install Foundry once
git init && forge install foundry-rs/forge-std OpenZeppelin/openzeppelin-contracts@v5.0.2
forge build
forge test -vv
```

The tests cover: hand-computed `getAmountOut` vectors, first / proportional / unbalanced deposits (excess is not
taken), partial and last-provider withdrawal, swaps in both directions, `minAmountOut`, donations, `sync`/`skim`,
`getAmountIn`, no-approve reverts, re-entrancy through a callback token, fuzzing of `getAmountOut(x) < reserveOut`, and
the invariant `reserveA × reserveB` never decreases after random swap sequences.

## Extras

### TWAP oracle (`src/extras/MiniAMMTWAP.sol`)

A copy of the pool with a Uniswap V2-style time-weighted average price oracle. Before every change of reserves the
contract adds `price × seconds elapsed` to `price0CumulativeLast` / `price1CumulativeLast`. `updateOracle()` closes a
window of at least `PERIOD` (30 min) and stores `average = (cumulativeNow − cumulativeBefore) / seconds`;
`consult(token, amount)` converts an amount using that average. Cumulatives may overflow on purpose (only differences are
used). To fake a TWAP an attacker would have to hold a distorted price for the whole window and lose money to
arbitrageurs. The graded `src/MiniAMM.sol` is intentionally left without the oracle.

### Parity with Uniswap V2

`test/UniswapParity.t.sol` fuzzes `getAmountOut` against the exact formula of `UniswapV2Library`, and (optionally,
with `MAINNET_RPC_URL` set) against the real router and the real WETH/USDC pair on Ethereum mainnet.

### Frontend (`frontend/index.html`)

Single-file page (ethers v6 + MetaMask): connect wallet, load a pool, see reserves and price, swap with a slippage limit.

```bash
cd frontend && python3 -m http.server 8000     # then open http://localhost:8000
```

### Deploy to Sepolia

```bash
cp .env.example .env        # fill in PRIVATE_KEY (throw-away wallet!), SEPOLIA_RPC_URL, ETHERSCAN_API_KEY
source .env
forge script script/Deploy.s.sol:Deploy --rpc-url "$SEPOLIA_RPC_URL" --broadcast --verify --etherscan-api-key "$ETHERSCAN_API_KEY" -vvvv
```

Deployed contracts (fill in after deployment):

- MiniAMM: `https://sepolia.etherscan.io/address/<ADDRESS>#code`

## License

MIT
