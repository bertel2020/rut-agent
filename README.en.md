<p align="center">
  <img src="files/www/rut-agent/logo.svg" alt="RUT-Agent Logo" width="128" height="128">
</p>

<h1 align="center">RUT-Agent</h1>

[Deutsch](README.md)

MQTT telemetry, control and a built-in web GUI for the Teltonika RUTX50. The
service runs **on the router itself**: no cloud, no second machine polling the
router over SSH or Modbus. Built for a camper van, usable wherever a RUTX50
should report to a local MQTT broker.

> Private hobby project, not made by or affiliated with Teltonika. Use at your
> own risk. The web GUI, code comments and further docs are in German.

## Features

- **Status:** signal, cells, temperature, SIM, data usage and quota, GPS
  position, multi-WAN, Wi-Fi clients, WireGuard, system load, firmware state
- **Alerts:** separate topics when signal level, GPS fix, WAN source,
  WireGuard or load level change
- **Control:** Wi-Fi (all, 2.4 GHz, 5 GHz), mobile data, SIM slot, reconnect,
  reboot, speed test
- **Web GUI:** status, control and admin, sign-in with your RutOS account,
  works offline

## Requirements

- Teltonika RUTX50; tested with RutOS 00.07.25.2 to 00.07.26
- Python 3 on the router (present on the test device)
- An MQTT broker on your network (not needed for the GUI alone)
- SSH access as `root`; macOS or Linux to build the package

Other models and firmware versions are untested. `probe.sh` checks on the
router, read-only, whether the expected interfaces exist.

## Installation

Build the package and install it (replace `192.168.1.1` if needed):

```sh
./build-ipk.sh
scp rut-agent_1.1.0_all.ipk root@192.168.1.1:/tmp/
ssh root@192.168.1.1 opkg install /tmp/rut-agent_1.1.0_all.ipk
```

Without a package: `ROUTER_HOST=192.168.1.1 ./install.sh`

## Setup

1. Open `http://192.168.1.1:8080/rut-agent/` (or HTTPS on port 8443, with the
   router's self-signed certificate).
2. Sign in with your RutOS account.
3. On the *Admin* tab, enter the broker address and credentials and restart the
   service.

All settings live in `/etc/rut-agent.conf`, commented in the
[template](files/etc/rut-agent.conf).

## MQTT

All topics are under `service/router/`, commands under `service/router/cmd/`.
See the [topic reference](docs/topics.md) (German).

## Security

Meant for your **own, trusted LAN**. Do not expose ports 8080/8443 or the
broker to the internet.

- Anyone who may publish to `service/router/cmd/#` can switch and reboot the
  router. Protect the broker with a password and ACLs.
- MQTT is unencrypted (no TLS); the broker password is visible in the router's
  process list.
- The GUI is also served over HTTP; use HTTPS to sign in.
- Write actions in the GUI require the RutOS group `root` or `admin`.
- MQTT data includes location, IMEI and Wi-Fi device names.

## Firmware updates

Installation adds its files to `/etc/sysupgrade.conf`, so the agent survives an
update with *Keep settings*; if installed as a package, RutOS also restores the
opkg entry. Without *Keep settings*, install the package again.

## Uninstall

```sh
ssh root@192.168.1.1 opkg remove rut-agent
```

After a script install: `./uninstall.sh` (`--purge` also removes the config).

## More

- [Changelog](CHANGELOG.en.md)

## Support

A free hobby project. If you like it:

[Buy Me a Coffee](https://buymeacoffee.com/bertel2020) ·
[Ko-fi](https://ko-fi.com/bertel2020) ·
[PayPal](https://paypal.me/RobertoMartins)

## License

[MIT](LICENSE)
