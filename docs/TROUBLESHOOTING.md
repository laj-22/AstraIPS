# Troubleshooting Guide

Practical solutions for issues you may encounter when deploying AstraIPS.
Each entry gives the message you see, why it happens, and what to do.

Start with the installation verifier — it checks every component and reports
exactly what is missing:

```bash
./installer/verify_install.sh
```

---

## Contents

1. [Installation](#installation)
2. [Snort 3 and libdaq](#snort-3-and-libdaq)
3. [Python environment](#python-environment)
4. [Machine learning model](#machine-learning-model)
5. [Packet capture](#packet-capture)
6. [MQTT connectivity](#mqtt-connectivity)
7. [Router scanning](#router-scanning)
8. [Remote administration](#remote-administration)
9. [Deployment paths](#deployment-paths)
10. [Diagnostics](#diagnostics)

---

## Installation

### The installer stops with a missing build tool

```
Required build tools missing: git cmake
```

The installer resolves build dependencies against your distribution's archive
and stops early if the toolchain is incomplete. Install the named packages and
re-run:

```bash
sudo apt install git cmake make pkg-config
sudo ./installer/install.sh
```

### Some packages are reported as skipped

```
not in this archive, skipping: libpcre3-dev
```

This is expected. Package names differ between Debian releases and
derivatives — `libpcre3-dev` is absent from Debian 13, and `libdnet-dev` and
`libdumbnet-dev` are alternatives of each other. The installer selects whichever
your archive provides and skips the rest. Installation continues normally.

### How long does installation take?

30–60 minutes on a Raspberry Pi 5. Snort 3 and libdaq are compiled from source,
which dominates the time. Subsequent runs detect the existing build and skip it.

---

## Snort 3 and libdaq

### `snort: command not found`

Snort installs to `/usr/local/bin`, which is not always on `PATH` under `sudo`:

```bash
export PATH=$PATH:/usr/local/bin
```

### `libdaq.so.3: cannot open shared object file`

libdaq installs to `/usr/local/lib`. Refresh the dynamic linker cache:

```bash
sudo ldconfig
ldd $(command -v snort) | grep libdaq    # should resolve to /usr/local/lib
```

### Inline mode is required for blocking

Inline enforcement needs libdaq built with the NFQ module. Confirm:

```bash
snort --daq-list | grep nfq     # expect: nfq(v8): live inline multi
pkg-config --modversion libdaq  # expect: 3.0.23 or newer
```

If `nfq` is absent, install the netfilter headers and rebuild:

```bash
sudo apt install libnetfilter-queue-dev libmnl-dev libnfnetlink-dev
sudo ./installer/install.sh
```

> If the Snort log reports `passive` rather than `inline`, traffic is being
> inspected but **not blocked**.

---

## Python environment

### `error: externally-managed-environment`

Debian 12 and later block system-wide `pip` installs. The installer passes
`--break-system-packages`; use the same flag for manual installs, or create a
virtual environment.

### A component reports a missing module

Install the declared dependency set:

```bash
pip3 install --break-system-packages -r requirements.txt
```

`paramiko` is required for router scanning, `paho-mqtt` for the MQTT router and
`psutil` for system monitoring.

### Running a component directly

Components import each other as top-level modules, so include both the project
root and `scripts/` on the path. `./mqttlive` does this for you:

```bash
PYTHONPATH="$PWD/scripts:$PWD" python3 scripts/mqtt_router.py
```

---

## Machine learning model

### `TensorFlow not available - ML detection will be disabled`

The detection engine requires TensorFlow. Install it:

```bash
pip3 install --break-system-packages tensorflow
python3 -c "import tensorflow as tf; print(tf.__version__)"
```

Current TensorFlow releases publish `aarch64` wheels, including for Python 3.13.
Without it the system still runs, using heuristic detection only.

### The engine loads the Keras model instead of the TFLite model

```
TFLite loading failed: Select TensorFlow op(s) ... not supported
Attempting to load Keras model instead...
Keras model loaded successfully (using full TensorFlow).
```

This is normal on ARM64 and requires no action. `ips_model.tflite` is built with
Select TensorFlow ops, which need a Flex delegate that has no ARM64 build, so
the engine uses the equivalent `ips_model.keras`. **Detection behaviour is
identical** — it is the same trained model.

### Confirming the model pipeline

```bash
cd ml-models && python3 - <<'PY'
import json, pickle, pandas as pd, tensorflow as tf
ap  = json.load(open("config.json"))["asset_paths"]
tok = pickle.load(open(ap["ml_tokenizer"], "rb"))
mdl = tf.keras.models.load_model(ap["ml_model"].replace(".tflite", ".keras"))
kb  = pd.read_excel(ap["vectorizer_data"], sheet_name="Sheet1")
from tensorflow.keras.preprocessing.sequence import pad_sequences
pad = pad_sequences(tok.texts_to_sequences(["test payload"]), maxlen=mdl.input_shape[1])
print("model parameters:", mdl.count_params())
print("knowledge base rows:", len(kb))
print("score:", float(mdl.predict(pad, verbose=0)[0][0]))
PY
```

---

## Packet capture

Each session writes a capture to `logs/pcap/snort_traffic.pcap`, filtered to the
MQTT ports:

```
tcpdump -U -i <interface> -w <session>/pcap/snort_traffic.pcap port 1883 or port 1889
```

`tcpdump` must be installed — `libpcap-dev` alone is not sufficient:

```bash
sudo apt install tcpdump tshark
```

### The capture file is 24 bytes

24 bytes is a valid capture containing only the file header: capture is working,
but no matching traffic passed the interface.

> **Traffic from the IPS host itself is not captured.** Publishing with
> `-h 127.0.0.1` sends packets over the loopback interface, while the capture
> listens on `eth0` or `wlan0`. This is correct for production, where clients are
> remote, but it makes local tests appear to fail.

Publish from another machine on the same network:

```bash
mosquitto_pub -h <ips-host-ip> -p 1889 -t test/commands -m "test"
```

### Reading the capture

The router listens on port 1889, which Wireshark does not treat as MQTT by
default. Supply the mapping:

```bash
tshark -r logs/pcap/snort_traffic.pcap -d tcp.port==1889,mqtt -Y mqtt \
       -T fields -e mqtt.topic -e mqtt.msg
```

---

## MQTT connectivity

### Where clients should connect

The MQTT router listens on **port 1889** on all interfaces. Port 1883 is
redirected to 1889 for traffic routed through the host; remote clients should
target **1889** directly:

```bash
mosquitto_pub -h <ips-host-ip> -p 1889 -t test/commands -m "test"
```

### Confirming the router is listening

```bash
sudo ss -tlnp | grep 1889      # expect a python3 listener on 0.0.0.0:1889
```

The system also stops any existing `mosquitto` broker on startup to avoid a port
conflict, and restores it on shutdown.

---

## Router scanning

Router scanning is optional and disabled by default. To enable it:

```bash
cp router-config/router_config.json.example router-config/router_config.json
chmod 600 router-config/router_config.json
```

Then set `enabled`, `router_ip`, `router_user` and `router_pass`. Confirm it is
being read:

```bash
./installer/verify_install.sh | grep -i router    # expect: Router scanning enabled
```

> `router-config/router_config.json` is excluded by `.gitignore`. Keep your
> credentials out of version control.

### Login fails

- The router must expose SSH; many consumer routers provide only a web interface.
- `paramiko` must be installed.
- Verify manually: `ssh <router_user>@<router_ip>`

---

## Remote administration

AstraIPS enforces inline. At its highest escalation stage it blocks a device by
MAC address on both the INPUT and OUTPUT chains. **If that device is the machine
you are administering from, your session will drop.**

Identify your own machine before starting a session:

```bash
sudo env ADMIN_IP=<your-ip> ADMIN_MAC=<your-mac> ./mqttlive eth0
```

Confirm the whitelist is active in the startup output:

```
Admin IP detected: 192.0.2.50 - Whitelisted from blocking
```

`ADMIN_MAC` is the more reliable of the two, because internal enforcement calls
may supply only a MAC address. Both are honoured.

### Removing a block

Blocks are not persistent, so a reboot clears them. To remove one directly:

```bash
sudo iptables -S | grep mac-source
sudo iptables -D INPUT  -m mac --mac-source <MAC> -j DROP
sudo iptables -D OUTPUT -m mac --mac-destination <MAC> -j DROP
```

### Verifying a clean shutdown

The session removes its own NFQUEUE and NAT rules on exit:

```bash
sudo iptables -S | grep -c NFQUEUE           # expect 0
sudo iptables -t nat -S | grep -c REDIRECT   # expect 0
```

If a session ended abnormally:

```bash
./installer/kill_all_processes.sh
```

### Bounding a first session

```bash
sudo timeout 120 env ADMIN_MAC=<your-mac> ./mqttlive eth0
```

---

## Deployment paths

### `installer/fix_paths.sh`

Run this after copying the project to a new machine. It rewrites absolute paths
and directory names to match the local installation.

> Run it on deployment copies only. It writes machine-specific absolute paths
> into the files, so it should not be run inside a repository you intend to
> publish or share.

It is idempotent and safe to re-run.

### A component cannot be found

```
Error: snort_mqtt_enhanced.py not found!
```

Components are located relative to `mqttlive`, in `scripts/` or alongside it.
If the layout has been changed, point the tool at the project root:

```bash
export ASTRAIPS_HOME=/path/to/AstraIPS
```

---

## Diagnostics

Normal runs print status only. For verbose internal diagnostics:

```bash
sudo ASTRAIPS_DEBUG=1 ./mqttlive eth0
```

Per-session logs and database:

```
logs/session.db                  unified database for all runs
logs/logs/                        component logs
logs/pcap/snort_traffic.pcap      packet capture
logs/exports/                     exported reports
```

Useful queries:

```bash
sqlite3 logs/session.db "SELECT topic, payload, status, blocked
                         FROM mqtt_traffic ORDER BY rowid DESC LIMIT 10;"
sqlite3 logs/session.db "SELECT COUNT(*) FROM snort_alerts;"
```
