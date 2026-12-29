<p align="center">
  <img src="files/www/rut-agent/logo.svg" alt="RUT-Agent Logo" width="128" height="128">
</p>

<h1 align="center">RUT-Agent</h1>

<p align="center">Your Teltonika RUTX50 over MQTT and in its own web GUI: see status, switch Wi-Fi and mobile data, all local on the router.</p>

<p align="center">
  <img src="https://img.shields.io/badge/Teltonika-RUTX50-0A4FB0" alt="Teltonika RUTX50">
  <img src="https://img.shields.io/badge/RutOS-00.07.26-2F8FFF" alt="RutOS 00.07.26">
  <img src="https://img.shields.io/badge/MQTT-3.1.1-660066?logo=mqtt&logoColor=white" alt="MQTT">
  <img src="https://img.shields.io/badge/Version-1.1.0-informational" alt="Version 1.1.0">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-green" alt="License"></a>
</p>

<p align="center">
  <a href="https://buymeacoffee.com/bertel2020"><img src="https://img.shields.io/badge/Buy%20Me%20a%20Coffee-support-FFDD00?logo=buy-me-a-coffee&logoColor=black" alt="Buy Me a Coffee"></a>
  <a href="https://ko-fi.com/bertel2020"><img src="https://img.shields.io/badge/Ko--fi-support-FF5E5B?logo=ko-fi&logoColor=white" alt="Ko-fi"></a>
  <a href="https://paypal.me/RobertoMartins"><img src="https://img.shields.io/badge/PayPal-donate-00457C?logo=paypal&logoColor=white" alt="PayPal"></a>
</p>

<p align="center"><em><a href="README.md">Deutsche Version</a></em></p>

**RUT-Agent** is a small service that runs **on the router itself**. It reads mobile network, data usage, GPS, Wi-Fi, WireGuard and system values locally, reports them to your MQTT broker and accepts commands from there. It also ships its own phone-friendly web interface. No cloud, and no second machine polling the router over SSH or Modbus.

It was built for a camper van and fits wherever a RUTX50 should be part of Home Assistant, Node-RED or your own dashboard. The web GUI, code comments and the further docs are **in German**.

## Screenshots

All images show sample data.

<table>
  <tr>
    <td width="33%" valign="top">
      <p align="center"><b>Status</b></p>
      <img src="screenshots/handy-status.png" alt="Status" width="100%">
    </td>
    <td width="33%" valign="top">
      <p align="center"><b>Control</b></p>
      <img src="screenshots/handy-steuerung.png" alt="Control" width="100%">
    </td>
    <td width="33%" valign="top">
      <p align="center"><b>Admin</b></p>
      <img src="screenshots/handy-admin.png" alt="Admin" width="100%">
    </td>
  </tr>
</table>

<details>
<summary><b>The cards in detail</b></summary>

<table>
  <tr>
    <td width="50%" valign="top">
      <p align="center"><b>Mobile network</b></p>
      <img src="screenshots/karte-mobilfunk.png" alt="Mobile network" width="100%">
    </td>
    <td width="50%" valign="top">
      <p align="center"><b>Data usage</b></p>
      <img src="screenshots/karte-verbrauch.png" alt="Data usage" width="100%">
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <p align="center"><b>System load</b></p>
      <img src="screenshots/karte-auslastung.png" alt="System load" width="100%">
    </td>
    <td width="50%" valign="top">
      <p align="center"><b>WireGuard</b></p>
      <img src="screenshots/karte-wireguard.png" alt="WireGuard" width="100%">
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <p align="center"><b>Multi-WAN</b></p>
      <img src="screenshots/karte-multiwan.png" alt="Multi-WAN" width="100%">
    </td>
    <td width="50%" valign="top">
      <p align="center"><b>Location</b></p>
      <img src="screenshots/karte-standort.png" alt="Location" width="100%">
    </td>
  </tr>
</table>

<p align="center"><b>Wi-Fi clients</b></p>
<p align="center">
  <img src="screenshots/karte-wlan.png" alt="Wi-Fi clients" width="70%">
</p>

</details>

## Highlights

- **Mobile network:** signal and temperature with history, band, RSRP/RSRQ/SINR, cell, active SIM
- **Data usage:** per SIM by day, week, month and total, quota from RutOS, alert on unusually high usage
- **Network:** multi-WAN with failover history, named Wi-Fi clients, WireGuard peers with connection time
- **Device:** GPS position, load, RAM, flash, firmware state, detection of unplanned reboots
- **Control:** Wi-Fi (all, 2.4 GHz, 5 GHz), mobile data, SIM slot, reconnect, reboot, speed test
- **For automations:** separate alert topics, `agent_status` as MQTT last will
- **Lightweight:** one persistent MQTT connection, cache in RAM, no extra packages for MQTT

## Requirements

| Item | Requirement |
|---|---|
| Router | Teltonika RUTX50 |
| Firmware | tested with RutOS 00.07.25.2 to 00.07.26 |
| Software on the router | Python 3 (present on the test device) |
| Access | SSH as `root` |
| To build the package | macOS or Linux |
| Broker | any MQTT broker on your network; not needed for the GUI alone |

Other models and firmware versions are untested. `probe.sh` checks on the router whether the expected interfaces exist, without changing any settings.

## Quick start

`192.168.1.1` stands for your router's address.

1. **Build the package**

   ```sh
   git clone https://github.com/bertel2020/rut-agent.git
   cd rut-agent
   ./build-ipk.sh
   ```

2. **Install it on the router**

   ```sh
   scp rut-agent_1.1.0_all.ipk root@192.168.1.1:/tmp/
   ssh root@192.168.1.1 opkg install /tmp/rut-agent_1.1.0_all.ipk
   ```

   Without a package: `ROUTER_HOST=192.168.1.1 ./install.sh`

3. **Open the GUI:** `http://192.168.1.1:8080/rut-agent/`, or HTTPS on port 8443 (the router's self-signed certificate). Sign in with your RutOS account.
4. **Enter your broker:** save address and credentials on the *Admin* tab, then restart the service (*Dienst neu starten*).

Tip: add the page to your phone's home screen to start it like an app.

## Configuration

On the *Admin* tab or in `/etc/rut-agent.conf` ([template](files/etc/rut-agent.conf)). Changes apply after restarting the service.

| Setting | Default | Meaning |
|---|---|---|
| `MQTT_ENABLED` | `1` | `0`: GUI only, no broker |
| `MQTT_HOST`, `MQTT_PORT` | `192.168.1.10`, `1883` | broker address |
| `MQTT_USER`, `MQTT_PASS` | empty | credentials |
| `MAC_IFACE` | `br-lan` | interface for the reported MAC address |
| `POLL_INTERVAL_SYSTEM` | `60` | system poll interval in seconds |
| `POLL_INTERVAL_DATAUSAGE` | `900` | data usage poll interval |
| `WG_ENABLED`, `WG_INTERVAL` | `1`, `15` | WireGuard monitoring |
| `HANDSHAKE_TIMEOUT` | `180` | when a peer counts as disconnected |

## MQTT

All topics are under `service/router/`, commands under `service/router/cmd/`. See the **[topic reference](docs/topics.md)** (German).

```sh
# listen
mosquitto_sub -h 192.168.1.10 -t 'service/router/#' -v
# switch Wi-Fi off (never publish retained)
mosquitto_pub -h 192.168.1.10 -t service/router/cmd/wifi -m 0
```

Home Assistant example (`configuration.yaml`):

```yaml
mqtt:
  sensor:
    - name: "Router signal"
      state_topic: "service/router/system"
      value_template: "{{ value_json.signal_dbm }}"
      unit_of_measurement: "dBm"
      device_class: signal_strength
      availability_topic: "service/router/agent_status"
  switch:
    - name: "Router Wi-Fi"
      command_topic: "service/router/cmd/wifi"
      state_topic: "service/router/wifi_state"
      payload_on: "1"
      payload_off: "0"
```

## Security and privacy

Meant for your **own, trusted LAN**. Do not expose ports 8080/8443 or the broker to the internet.

- Anyone who may publish to `service/router/cmd/#` can switch and reboot the router. Protect the broker with a password and ACLs.
- MQTT is unencrypted (no TLS); the broker password is visible in the router's process list.
- The GUI is also served over HTTP; use HTTPS to sign in.
- Write actions in the GUI require the RutOS group `root` or `admin`.
- MQTT data includes location, IMEI and Wi-Fi device names.
- Nothing is sent to third parties. Only the speed test (on demand) and the OpenStreetMap link reach the internet.

## Firmware updates

Installation adds its files to `/etc/sysupgrade.conf`, so the agent survives an update with *Keep settings*; if installed as a package, RutOS also restores the opkg entry. Without *Keep settings*, install the package again.

## Troubleshooting

| Problem | What helps |
|---|---|
| Badge says the service does not respond | `ssh root@192.168.1.1 /etc/init.d/rut-agent restart`, check *Admin → Logs* or `logread` |
| Nothing arrives at the broker | check `MQTT_ENABLED`, address and credentials, restart the service |
| No quota shown | no data limit is configured for the SIM in RutOS |
| Data usage says no data | wait for the first poll (up to 15 minutes) |
| HTTPS certificate warning | expected: the router's self-signed certificate |
| WireGuard values jump | RutOS also reports WireGuard itself; disable one source |

## Uninstall

```sh
ssh root@192.168.1.1 opkg remove rut-agent
```

After a script install: `./uninstall.sh` (`--purge` also removes the config).

## Contributing

Bugs and ideas are welcome as [issues](https://github.com/bertel2020/rut-agent/issues), ideally with router model, firmware version and log lines. Redact serial numbers, IMEI, MAC addresses and location first. Reports from other Teltonika models are especially welcome.

## More

- [Topic reference](docs/topics.md)
- [Technical notes](docs/technik.md)
- [Changelog](CHANGELOG.en.md)

## Disclaimer

A private, free hobby project without warranty; use at your own risk. The agent changes router settings (such as Wi-Fi and mobile data). It is unofficial and not affiliated with Teltonika; Teltonika, RUTX and RutOS are trademarks of their owners.

## License

[MIT](LICENSE) · Copyright 2026 bertel2020
