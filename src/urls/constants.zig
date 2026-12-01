//! The named limits of the URL file (docs/design.md §10 and §12).

/// The URLs of one run: the lines of the file that hold one.
pub const urls_max: u32 = 4_096;

/// The bytes of one URL.
pub const url_bytes_max: u32 = 2_048;

/// The bytes of a host name (RFC 1035 §2.3.4, less the root label).
pub const host_name_bytes_max: u32 = 253;

/// The port of a URL that names none (RFC 9110 §4.2.1 and §4.2.2).
pub const port_http: u16 = 80;
pub const port_https: u16 = 443;

/// The parts of an IPv4 address in dotted form, and the most one part may be.
pub const ipv4_parts: u32 = 4;
pub const ipv4_part_max: u32 = 255;
