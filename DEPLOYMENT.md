# Deployment Guide

This guide covers running fits-jruby as a hardened systemd service on
**Ubuntu 22.04 LTS**. The result is a socket at `/run/fits/fits.sock` owned by
an unprivileged `fits` user, reachable by any application whose OS user belongs
to the `fits` group.

---

## Prerequisites

- OpenJDK 17 installed system-wide (see [INSTALL.md](INSTALL.md) Step 1).
- JRuby 9.4.16.1 installed via **RVM under the `fits` service user's home** (`/var/fits/.rvm/…`). The service user has no login shell, so use [INSTALL.md](INSTALL.md) Step 2, **Option A2**, right after creating the user in Step 1 below.
- FITS 1.6.0 unzipped to a stable location, e.g. `/opt/fits-1.6.0` (or `/usr/local/tools/fits-1.6.0`).
- **FITS tool OS dependencies installed** — the OS packages FITS's bundled tools
  need (python3, the ExifTool Perl libraries, MediaInfo libs, the `file`
  command). The Docker image installs these automatically, but a host/systemd
  install must install them manually; see
  [INSTALL.md](INSTALL.md) → "FITS tool OS dependencies". Without them the
  server boots but examinations fail or degrade.
- The `fits-jruby` repository checked out to a stable location, e.g.
  `/opt/fits-jruby`.
- Dependencies installed: `cd /opt/fits-jruby && bundle config set --local without 'development test' && bundle install`.

---

## Step 1 — Create the service user

Create a dedicated system account. The account is given a home directory under
`/var/fits` (not under `/home`) to host the per-user RVM installation; it still
has no interactive login.

```bash
sudo groupadd --system fits
sudo useradd --system --create-home --home-dir /var/fits \
             --shell /usr/sbin/nologin --gid fits fits
```

Next, install RVM and JRuby **for this user** with
[INSTALL.md](INSTALL.md) Step 2, Option A2 (the account has no login shell, so
the RVM commands need the `sudo -H -u fits bash` form shown there).

---

## Step 2 — Grant the calling application access to the socket

The socket will be owned `fits:fits` with permissions `0660`. Any OS user that
belongs to the `fits` group can connect to it.

Add the application's service user (e.g. `avi` or `deployer`) to the `fits`
group:

```bash
sudo usermod -aG fits deployer
```

The new group membership takes effect on the next login or service restart for
that user.

---

## Step 3 — Grant the fits user read access to media directories

FITS examines files by path. The `fits` user must be able to read whatever
directories your application stores media in. The safest approach is to add the
`fits` user to the group that owns those directories, or to use ACLs:

```bash
# Example: add fits to the group that owns /srv/media
sudo usermod -aG media fits

# Alternative: grant read-only ACL access
sudo setfacl -R -m u:fits:rX /srv/media
```

Do **not** make media directories world-readable just for FITS.

---

## Step 4 — Create the systemd service unit

Create `/etc/systemd/system/fits.service` with the following contents. Replace
the bracketed placeholders with your actual paths:

```ini
[Unit]
Description=fits-jruby Unix socket server
Documentation=https://github.com/bbarberBPL/fits-jruby
After=network.target
# Restart if it crashes; systemd will back off automatically on rapid failures.

[Service]
Type=simple
User=fits
Group=fits

# systemd creates /run/fits on start and removes it on stop.
RuntimeDirectory=fits
RuntimeDirectoryMode=0750

# UMask=0117 means new files get 0660 (rw-rw----), so the socket is
# accessible by the fits group but not world-readable.
UMask=0117

WorkingDirectory=/opt/fits-jruby

# RVM wrapper: generated automatically by `rvm install` (see INSTALL.md Step 2, A2).
# It bakes in GEM_HOME/GEM_PATH/PATH, so systemd needs no login shell
# (no `bash -lc` / `rvm-exec` layer) — NoNewPrivileges=yes and the rest of
# the hardening are unaffected.
ExecStart=/var/fits/.rvm/wrappers/jruby-9.4.16.1/jruby bin/fits-server

# -- Environment ------------------------------------------------------------
Environment=FITS_HOME=/opt/fits-1.6.0
Environment=FITS_SOCKET_PATH=/run/fits/fits.sock
Environment=FITS_QUEUE_CAPACITY=64
Environment=FITS_LOG_LEVEL=info
# Stalled-client protection: disconnect clients that never send a request
# line within FITS_READ_TIMEOUT seconds, or never drain the response within
# FITS_WRITE_TIMEOUT seconds.
Environment=FITS_READ_TIMEOUT=5
Environment=FITS_WRITE_TIMEOUT=30

# JVM heap and GC tuning. Tune -Xmx up only if STATS shows heap_used_bytes
# approaching heap_max_bytes. See "Monitoring" below.
Environment="JAVA_OPTS=-Xms256m -Xmx1g -XX:+UseG1GC -XX:MaxGCPauseMillis=200 -XX:+ExitOnOutOfMemoryError"

# -- Hardening --------------------------------------------------------------
NoNewPrivileges=yes
ProtectSystem=strict
# ProtectHome=read-only governs /home, /root, and /run/user — it does NOT
# govern /var/fits. It is ProtectSystem=strict (above) that makes /var/fits
# readable-but-not-writable, which is exactly what the RVM wrapper needs
# (read-only gem tree). Do NOT add /var/fits to ReadWritePaths.
ProtectHome=read-only
PrivateTmp=yes

# Allow reads from FITS jars and from media paths examined by FITS.
# Add additional ReadOnlyPaths= entries for each media directory the fits
# user needs to read.
ReadOnlyPaths=/opt/fits-1.6.0 /opt/fits-jruby

# The server uses only Unix-domain sockets; block all others.
RestrictAddressFamilies=AF_UNIX

# Hard ceiling: slightly above -Xmx to allow JVM overhead.
MemoryMax=1500M

# -- Reliability ------------------------------------------------------------
Restart=on-failure
RestartSec=5s

# -- Logging ----------------------------------------------------------------
# Logs go to journald; retrieve with: journalctl -u fits.service
StandardOutput=journal
StandardError=journal
SyslogIdentifier=fits-jruby

[Install]
WantedBy=multi-user.target
```

> **Note on `/run` vs `/var/run`:** On Ubuntu 22.04, `/var/run` is a symlink to
> `/run`. Use `/run/fits/fits.sock` (the canonical path). The `RuntimeDirectory=fits`
> directive instructs systemd to create `/run/fits` before starting the service
> and to remove it when the service stops, so no manual `mkdir` is needed.

> **Note on FITS log4j logging:** FITS bundles log4j-core and would normally
> write a `fits.log` in the working directory. The project ships
> `config/log4j2.xml`, which replaces the bundled config with a console-only
> appender targeting stderr. This means no stray `fits.log` is ever created,
> and all FITS internal log output is captured by journald together with the
> Ruby logger output (both appear under `journalctl -u fits.service`). No
> additional configuration is required.

---

## Step 5 — Enable and start the service

```bash
sudo systemctl daemon-reload
sudo systemctl enable fits.service
sudo systemctl start fits.service
```

Check that it started cleanly:

```bash
sudo systemctl status fits.service
```

Look for `Active: active (running)` in the output.

View logs:

```bash
journalctl -u fits.service -f
```

The server logs `ready: listening on /run/fits/fits.sock (queue capacity 64)`
when it is accepting connections.

---

## Step 6 — Verify

From any account in the `fits` group:

```bash
printf '/etc/hostname\n' | socat - UNIX-CONNECT:/run/fits/fits.sock
```

A successful response starts with `<?xml`. If you see `ERROR:` check the logs
with `journalctl -u fits.service`.

---

## Operational behavior

A few runtime behaviors are worth knowing when reasoning about the service or
configuring alerts:

- **Socket permissions.** The Unix socket is created with mode `0660` in code on
  bind (group-restricted), not left to the ambient umask. Who can connect is
  therefore determined by the process's group plus this mode — a permissive
  umask cannot make the socket world-connectable. Group ownership comes from the
  process's gid (`Group=fits` in the unit); the server does not `chown`.
  Production deployments should set `FITS_SOCKET_PATH` explicitly (e.g.
  `FITS_SOCKET_PATH=/run/fits/fits.sock` as shown in the service unit above).
  The strict ownership/`0700` check — which refuses to boot if the socket's
  parent directory is not owned by the server's uid with mode `0700` — applies
  **only** to the local/dev tmpdir fallback (`/tmp/fits-<uid>/…`). A
  platform-managed directory such as `/run/fits` (typically `0750` or `0755`
  under `RuntimeDirectory=fits`) is accepted without complaint.
- **Worker self-healing.** The single worker thread self-heals on unexpected
  crashes: if it dies while the server is running it is respawned automatically
  (with a short increasing backoff). This is transparent and needs no action.
- **Repeated-crash give-up.** If the worker crashes repeatedly (sustained OOM,
  persistent fatal error), the server stops thrashing after
  `MAX_CONSECUTIVE_RESPAWNS` (5) rapid respawns, logs a single fatal line of the
  form `worker repeatedly crashed (N times); giving up respawning`, and then
  **exits the process non-zero** so systemd's `Restart=on-failure` starts a
  clean one. **Alert on that fatal log line** — it means every request was
  hanging until the restart, and a recurring pattern points at a systemic
  problem (bad config, chronic OOM) that a restart alone will not fix.

### Operational trade-offs

These are inherent to the current design — they are documented here, not
controlled by configuration knobs.

1. **Shutdown grace.** On `systemctl stop` (SIGTERM), the server stops
   accepting connections, then waits up to 5 seconds for an in-flight
   examination to finish before killing the worker thread and exiting cleanly
   (exit 0). This 5 s bound is set by the server itself (`Thread#join(5)` in
   the worker drain) — NOT by systemd's `TimeoutStopSec`. Tuning
   `TimeoutStopSec` in the unit will not change it. The kill is bounded (an
   examination cannot block shutdown forever) and visible in the journal.
2. **Serial worker.** One examination runs at a time by design; FITS is not
   thread-safe and parallel workers would multiply heap cost. A large file blocks
   the queue for its duration. Idle or slow clients are bounded by
   `FITS_READ_TIMEOUT` (default 5 s), which disconnects clients that connect but
   never send a request line, keeping the worker free.
3. **Installer redirects.** The build-time `bin/setup` installer follows up to 5
   https redirects when fetching the FITS zip. Every redirect must stay on https
   (http redirects are refused). The downloaded archive is integrity-checked
   against the pinned SHA-256 before extraction.

## Monitoring

### Polling STATS

The `STATS` command returns a JSON snapshot of server health without running
FITS. It is safe to poll frequently (it is logged only at `debug` level to
avoid polluting examination logs).

```bash
printf 'STATS\n' | socat - UNIX-CONNECT:/run/fits/fits.sock
```

The response shape and the meaning of every field are documented once, in the
README's [STATS command](README.md#stats-command) section.

### Alerts to configure

| Signal | What it means | Action |
|--------|--------------|--------|
| `queue_depth` rising and not returning to 0 | The server cannot keep up with incoming requests | Check `processing` is `true` (server is working); consider reducing upstream concurrency or increasing `FITS_QUEUE_CAPACITY` |
| `heap_used_bytes` consistently above 80% of `heap_max_bytes` | Heap headroom is low | Increase `-Xmx` (and `MemoryMax=`) in the service unit, then `systemctl daemon-reload && systemctl restart fits.service` |
| `requests_error / requests_total` ratio rising | Examination failures or protocol/validation errors are rising | Check `journalctl -u fits.service` for `ERROR:` lines; verify file permissions and format support |
| Service restarts frequently (`systemctl status fits.service`) | OOM kill, unexpected exception, or bad config | Check journal; `-XX:+ExitOnOutOfMemoryError` triggers a clean exit so systemd can restart rather than leaving a wedged process |

### Simple polling script

```bash
#!/usr/bin/env bash
# Poll STATS every 30 seconds and print a summary line.
SOCK=/run/fits/fits.sock
while true; do
  stats=$(printf 'STATS\n' | socat - UNIX-CONNECT:"$SOCK" 2>/dev/null)
  if [ -n "$stats" ]; then
    echo "$(date -Iseconds) $stats"
  else
    echo "$(date -Iseconds) ERROR: could not connect to $SOCK"
  fi
  sleep 30
done
```

Pipe this through `jq` for formatted output or into a monitoring system (e.g.
Prometheus textfile collector, Datadog custom check, or Nagios passive check).

### Dependency security

`rake audit` (`bundle-audit check --update`) scans only `Gemfile.lock` — that is,
the **Ruby** dependencies of this wrapper. It does **not** see the **Java jars**
that FITS bundles under `$FITS_HOME/lib` (log4j-core, Tika, PDFBox, and others),
so CVEs in those jars will not surface in our tooling.

Those jars are FITS's responsibility. Operators should:

- Track FITS releases and apply security updates promptly (a new FITS release is
  the normal path to updated jars).
- Optionally scan `$FITS_HOME/lib` with a Java-aware tool such as
  [OWASP Dependency-Check](https://owasp.org/www-project-dependency-check/) or
  [`grype`](https://github.com/anchore/grype) as part of a periodic audit.

For context: the bundled `log4j-core` is 2.19.0, which is past the Log4Shell
(CVE-2021-44228) fix line, and our `config/log4j2.xml` is console-only with no
message lookups, so that specific attack surface does not apply here. This note
is about the general blind spot, not a known active vulnerability.

---

## JVM and GC tuning

The service unit sets these `JAVA_OPTS` by default:

```
-Xms256m -Xmx1g -XX:+UseG1GC -XX:MaxGCPauseMillis=200 -XX:+ExitOnOutOfMemoryError
```

| Flag | Purpose |
|------|---------|
| `-Xms256m` | Initial heap. Kept modest (1/4 of `-Xmx`) so the process starts lean; the JVM grows the heap toward `-Xmx1g` on demand. Raise it toward `-Xmx` only if early heap-growth pauses become a concern. |
| `-Xmx1g` | Maximum heap. FITS is comfortable under 512 MB for ordinary files; 1 GB gives headroom for larger media. |
| `-XX:+UseG1GC` | G1 garbage collector (default on JDK 17). Suits a moderate heap with low-pause goals. |
| `-XX:MaxGCPauseMillis=200` | Target maximum GC pause of 200 ms. |
| `-XX:+ExitOnOutOfMemoryError` | Exit immediately on OOM so systemd can restart a wedged process. |

Adjust `-Xmx` (and the matching `MemoryMax=` in the service unit) based on what
`STATS` reports for `heap_used_bytes` vs. `heap_max_bytes` under your typical
file load.

If the server runs in a container, replace `-Xmx1g` with
`-XX:MaxRAMPercentage=50` to let the JVM respect cgroup memory limits
automatically.

---

## Concurrency behaviour under load

The server processes files **serially** and callers **queue rather than fail**;
the mechanics (acceptor thread, bounded queue, kernel listen backlog) are
described in the README's
[Concurrency and queuing](README.md#concurrency-and-queuing) section.

Per-connection latency under burst is roughly the number of requests ahead of it
in the queue times the per-file examination time. Watch `queue_depth` via
`STATS` to understand whether the server is keeping up.

If serial throughput is insufficient at a later date, the design allows adding a
small pool of `Fits` instances on parallel worker threads at roughly N× the heap
cost — but that is out of scope for the current version.
