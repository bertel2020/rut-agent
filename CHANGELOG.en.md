# Changelog

[Deutsch](CHANGELOG.md)

## 1.1.0

- **First public release**
  - Same features as 1.0.46
  - Neutral defaults: router `192.168.1.1` in the scripts, broker
    `192.168.1.10` in the config template
  - New documentation, MIT license
- **MQTT**
  - Retained commands are ignored (no reboot loop from a stored `reboot`)
  - User names and passwords containing spaces work and no longer show up in
    the process list
  - A silent broker connection is detected and re-established; a rejected
    subscription shows up in the log
- **Mobile data**
  - Can be switched back on when SIM 2 is in use; OFF now disables both SIM
    slots
- **Settings and GUI**
  - Saved values show up correctly at once and are no longer reverted by the
    next save
  - Invalid numbers are rejected, or replaced by the defaults at start-up
  - "Log out" ends the session on the router, for the RutOS web UI as well
  - Restarting the service several times no longer stops it for good
- **Security and package**
  - `probe.sh` prints keys, passwords and PINs as `***` only
  - The cache directory is created by the service only, symlinks in it are not
    followed
  - Files in the `.ipk` are owned by root
