// Time zones on Osmium OS: UTC by default, optional zoneinfo directory.

fn sysZoneDirs() : List<str> { ["/usr/share/zoneinfo", "/etc/zoneinfo"] }

fn sysLocalZone() : Zone { Zone.utc() }
