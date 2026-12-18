# Binance Kline Marker

Multi-language demonstration of consistent data processing and alignment.

This programming example is implemented in **Rust, Python, Go, Haskell, and OCaml**.  
All versions share the same input contract, configuration structure, and output schema.  
The only difference is the implementation language. The project is used to demonstrate data alignment capability and cross-language consistency.

Demo videos of the running services are available on my Upwork profile.

---

## Features

- Fetch Binance UI Klines (`/api/v3/uiKlines`)
- Convert each candle into a simple English marker:
  - `U` = Up (close > open)
  - `D` = Down (close < open)
  - `F` = Flat (within tolerance)
- Configurable per-IP rate limiting (sliding window)
- Optional IP whitelist
- Reverse-proxy aware real-IP detection (`X-Forwarded-For` / `X-Real-IP`)
- Periodic cleanup of expired rate-limit records
- Response body size limit (4 MiB)
- Hardened HTTP server timeouts
- Root path redirects to `/kline`
- Startup log prints a ready-to-use example URL

## Supported Languages

| Language | Status | Notes |
|----------|--------|-------|
| Go       | Implemented | Same config & output |
| Rust     | Implemented | Same config & output |
| Python   | Implemented | Same config & output |
| Haskell  | Reference implementation | This repository |
| OCaml    | Implemented | Same config & output |

Input parameters and JSON output structure are identical across all versions.

## Configuration (`config.json`)

```json
{
  "listen_port": 8080,
  "binance_api": "https://api.binance.com",
  "max_requests_per_minute": 30,
  "enable_whitelist": false,
  "whitelist_ips": ["127.0.0.1", "192.168.1.100"],
  "default_interval": "1m",
  "default_limit": 50,
  "cleanup_interval_seconds": 60
}
```

| Field | Description |
|-------|-------------|
| `listen_port` | HTTP listen port |
| `binance_api` | Binance API base URL |
| `max_requests_per_minute` | Per-IP rate limit (sliding 60s window) |
| `enable_whitelist` | Whether to enforce IP whitelist |
| `whitelist_ips` | Allowed client IPs when whitelist is enabled |
| `default_interval` | Default Kline interval when not provided |
| `default_limit` | Default limit when not provided (max 1000) |
| `cleanup_interval_seconds` | Interval for cleaning expired rate-limit entries |

## API

### `GET /kline`

**Query parameters**

| Parameter | Required | Default | Description |
|-----------|----------|---------|-------------|
| `symbol` | Yes | - | Trading pair, e.g. `BTCUSDT` |
| `interval` | No | from config | e.g. `1m`, `15m`, `1h` |
| `limit` | No | from config | Number of candles (max 1000) |
| `startTime` | No | - | Start time in milliseconds |
| `endTime` | No | - | End time in milliseconds |

**Example**

```
GET /kline?symbol=BTCUSDT&interval=15m&limit=100
```

**Response example**

```json
{
  "symbol": "BTCUSDT",
  "interval": "15m",
  "limit": 100,
  "count": 100,
  "markers": "UDUFDU...",
  "legend": "U=Up (Bullish), D=Down (Bearish), F=Flat",
  "data": [
    {
      "date_str": "20261216000000",
      "open": "43210.12",
      "close": "43255.40",
      "high": "43280.00",
      "low": "43190.50",
      "amo": "123.45",
      "data_time": "2026-12-16 00:00:00",
      "open_time": "1734307200000",
      "close_time": "1734308099999",
      "marker": "U"
    }
  ]
}
```

### Other endpoints

- `GET /` → 302 redirect to `/kline`
- `GET /health` → `{"status":"ok"}`

## Running (Go version)

```bash
# Place config.json in the same directory
go run main.go
```

On startup the service logs a ready-to-use example:

```
http://127.0.0.1:8080/kline?symbol=BTCUSDT&interval=15m&limit=100
```

## Rate Limiting & IP Handling

- Sliding window per real client IP
- When the request comes from a loopback address, the service checks `X-Forwarded-For` and `X-Real-IP`
- Expired IP records are cleaned periodically according to `cleanup_interval_seconds`
- Upstream response body is limited to 4 MiB

## Disclaimer

This is a **capability demonstration** showing config-driven design, rate limiting, real-IP handling, and consistent cross-language data processing.  
It is not a production trading system. Use at your own risk.
