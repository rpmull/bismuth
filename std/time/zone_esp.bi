// Time zones on the ESP32 chips: UTC, and what the program parses itself.

fn sysZoneDirs() : List<str> { List<str>() }

fn sysLocalZone() : Zone { Zone.utc() }
