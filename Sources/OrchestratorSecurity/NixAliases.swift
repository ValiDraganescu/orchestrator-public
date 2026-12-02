import Foundation

/// A CPE-style name: the `vendor:product` CVE records and NVD use. The
/// vendor is optional because CNAs often leave it generic (`n/a`).
public struct CPEProduct: Hashable, Sendable {
    public var vendor: String?
    public var product: String
    public init(_ product: String, vendor: String? = nil) {
        self.product = product
        self.vendor = vendor
    }
}

/// `pname → CPE product names` for the packages a Nix profile or Homebrew
/// usually holds (spec §8b). OSV has no Nix ecosystem, so these match on the
/// fast path only: CVE `affected[].product` (+ `vendor` when the alias
/// names one) with the generic version compare. A pname not in the table
/// matches its own name.
public enum NixAliases {
    public static let table: [String: [CPEProduct]] = [
        "openssl": [CPEProduct("openssl", vendor: "openssl")],
        "libressl": [CPEProduct("libressl", vendor: "openbsd")],
        "xz": [CPEProduct("xz_utils", vendor: "tukaani"), CPEProduct("xz", vendor: "tukaani")],
        "python3": [CPEProduct("python", vendor: "python"), CPEProduct("cpython", vendor: "python")],
        "python": [CPEProduct("python", vendor: "python")],
        "python3-minimal": [CPEProduct("python", vendor: "python")],
        "curl": [CPEProduct("curl", vendor: "haxx"), CPEProduct("curl", vendor: "curl"), CPEProduct("libcurl", vendor: "haxx")],
        "zlib": [CPEProduct("zlib", vendor: "zlib"), CPEProduct("zlib", vendor: "gnu")],
        "libxml2": [CPEProduct("libxml2", vendor: "xmlsoft")],
        "libxslt": [CPEProduct("libxslt", vendor: "xmlsoft")],
        "sqlite": [CPEProduct("sqlite", vendor: "sqlite")],
        "git": [CPEProduct("git", vendor: "git-scm"), CPEProduct("git", vendor: "git")],
        "openssh": [CPEProduct("openssh", vendor: "openbsd")],
        "gnutls": [CPEProduct("gnutls", vendor: "gnu")],
        "nodejs": [CPEProduct("node.js", vendor: "nodejs"), CPEProduct("nodejs", vendor: "nodejs")],
        "nodejs-slim": [CPEProduct("node.js", vendor: "nodejs")],
        "go": [CPEProduct("go", vendor: "golang")],
        "rustc": [CPEProduct("rust", vendor: "rust-lang")],
        "cargo": [CPEProduct("cargo", vendor: "rust-lang")],
        "ruby": [CPEProduct("ruby", vendor: "ruby-lang")],
        "perl": [CPEProduct("perl", vendor: "perl")],
        "php": [CPEProduct("php", vendor: "php"), CPEProduct("php-src", vendor: "php group")],
        "bash": [CPEProduct("bash", vendor: "gnu")],
        "zsh": [CPEProduct("zsh", vendor: "zsh")],
        "coreutils": [CPEProduct("coreutils", vendor: "gnu")],
        "glibc": [CPEProduct("glibc", vendor: "gnu")],
        "gcc": [CPEProduct("gcc", vendor: "gnu")],
        "binutils": [CPEProduct("binutils", vendor: "gnu")],
        "gnupg": [CPEProduct("gnupg", vendor: "gnupg")],
        "libgcrypt": [CPEProduct("libgcrypt", vendor: "gnupg")],
        "libgpg-error": [CPEProduct("libgpg-error", vendor: "gnupg")],
        "nettle": [CPEProduct("nettle", vendor: "nettle_project")],
        "libtasn1": [CPEProduct("libtasn1", vendor: "gnu")],
        "pcre2": [CPEProduct("pcre2", vendor: "pcre")],
        "pcre": [CPEProduct("pcre", vendor: "pcre")],
        "expat": [CPEProduct("libexpat", vendor: "libexpat_project"), CPEProduct("expat", vendor: "libexpat")],
        "libpng": [CPEProduct("libpng", vendor: "libpng")],
        "libjpeg-turbo": [CPEProduct("libjpeg-turbo", vendor: "libjpeg-turbo")],
        "libtiff": [CPEProduct("libtiff", vendor: "libtiff")],
        "libwebp": [CPEProduct("libwebp", vendor: "webmproject")],
        "freetype": [CPEProduct("freetype", vendor: "freetype")],
        "harfbuzz": [CPEProduct("harfbuzz", vendor: "harfbuzz_project")],
        "fontconfig": [CPEProduct("fontconfig", vendor: "fontconfig_project")],
        "cairo": [CPEProduct("cairo", vendor: "cairographics")],
        "glib": [CPEProduct("glib", vendor: "gnome")],
        "gettext": [CPEProduct("gettext", vendor: "gnu")],
        "ncurses": [CPEProduct("ncurses", vendor: "gnu")],
        "readline": [CPEProduct("readline", vendor: "gnu")],
        "libffi": [CPEProduct("libffi", vendor: "libffi_project")],
        "libyaml": [CPEProduct("libyaml", vendor: "pyyaml")],
        "jq": [CPEProduct("jq", vendor: "jq_project"), CPEProduct("jq", vendor: "jqlang")],
        "wget": [CPEProduct("wget", vendor: "gnu")],
        "gzip": [CPEProduct("gzip", vendor: "gnu")],
        "bzip2": [CPEProduct("bzip2", vendor: "bzip")],
        "zstd": [CPEProduct("zstandard", vendor: "facebook"), CPEProduct("zstd", vendor: "facebook")],
        "lz4": [CPEProduct("lz4", vendor: "lz4_project")],
        "brotli": [CPEProduct("brotli", vendor: "google")],
        "icu": [CPEProduct("international_components_for_unicode", vendor: "icu-project"), CPEProduct("icu", vendor: "unicode")],
        "libssh2": [CPEProduct("libssh2", vendor: "libssh2")],
        "libssh": [CPEProduct("libssh", vendor: "libssh")],
        "nghttp2": [CPEProduct("nghttp2", vendor: "nghttp2")],
        "libuv": [CPEProduct("libuv", vendor: "libuv")],
        "c-ares": [CPEProduct("c-ares", vendor: "c-ares_project"), CPEProduct("c-ares", vendor: "c-ares")],
        "libevent": [CPEProduct("libevent", vendor: "libevent_project")],
        "openldap": [CPEProduct("openldap", vendor: "openldap")],
        "krb5": [CPEProduct("kerberos_5", vendor: "mit"), CPEProduct("kerberos", vendor: "mit")],
        "cyrus-sasl": [CPEProduct("cyrus-sasl", vendor: "cyrusimap")],
        "postgresql": [CPEProduct("postgresql", vendor: "postgresql")],
        "redis": [CPEProduct("redis", vendor: "redis"), CPEProduct("redis", vendor: "redislabs")],
        "valkey": [CPEProduct("valkey", vendor: "valkey")],
        "nginx": [CPEProduct("nginx", vendor: "f5"), CPEProduct("nginx", vendor: "nginx")],
        "caddy": [CPEProduct("caddy", vendor: "caddyserver")],
        "vim": [CPEProduct("vim", vendor: "vim")],
        "neovim": [CPEProduct("neovim", vendor: "neovim")],
        "tmux": [CPEProduct("tmux", vendor: "tmux_project")],
        "docker": [CPEProduct("docker", vendor: "docker"), CPEProduct("moby", vendor: "mobyproject")],
        "ffmpeg": [CPEProduct("ffmpeg", vendor: "ffmpeg")],
        "imagemagick": [CPEProduct("imagemagick", vendor: "imagemagick")],
        "ghostscript": [CPEProduct("ghostscript", vendor: "artifex")],
        "pnpm": [CPEProduct("pnpm", vendor: "pnpm")],
        "yarn": [CPEProduct("yarn", vendor: "yarnpkg")],
        "deno": [CPEProduct("deno", vendor: "deno")],
        "bun": [CPEProduct("bun", vendor: "oven")],
        "gh": [CPEProduct("cli", vendor: "github")],
        "libarchive": [CPEProduct("libarchive", vendor: "libarchive")],
        "cpio": [CPEProduct("cpio", vendor: "gnu")],
        "tar": [CPEProduct("tar", vendor: "gnu")],
        "unzip": [CPEProduct("unzip", vendor: "unzip_project")],
        "sudo": [CPEProduct("sudo", vendor: "sudo_project")],
        "shadow": [CPEProduct("shadow", vendor: "shadow_project")],
        "systemd": [CPEProduct("systemd", vendor: "systemd_project")],
        "dbus": [CPEProduct("dbus", vendor: "freedesktop")],
        "libsodium": [CPEProduct("libsodium", vendor: "libsodium")],
        "mbedtls": [CPEProduct("mbed_tls", vendor: "arm")],
        "wolfssl": [CPEProduct("wolfssl", vendor: "wolfssl")],
        "nss": [CPEProduct("network_security_services", vendor: "mozilla"), CPEProduct("nss", vendor: "mozilla")],
        "nspr": [CPEProduct("netscape_portable_runtime", vendor: "mozilla")],
        "libksba": [CPEProduct("libksba", vendor: "gnupg")],
        "libidn2": [CPEProduct("libidn2", vendor: "gnu")],
        "libunistring": [CPEProduct("libunistring", vendor: "gnu")],
        "libpsl": [CPEProduct("libpsl", vendor: "libpsl_project")],
        "openjdk": [CPEProduct("openjdk", vendor: "oracle"), CPEProduct("jdk", vendor: "oracle")],
        "protobuf": [CPEProduct("protobuf", vendor: "google")],
        "grpc": [CPEProduct("grpc", vendor: "grpc")],
        "cmake": [CPEProduct("cmake", vendor: "cmake_project")],
        "ninja": [CPEProduct("ninja", vendor: "ninja_project")],
    ]

    /// Homebrew spells some formulae differently from nixpkgs.
    static let homebrewToNix: [String: String] = [
        "openssl@3": "openssl", "openssl@1.1": "openssl", "python@3.12": "python3", "python@3.13": "python3",
        "python@3.11": "python3", "node": "nodejs", "node@20": "nodejs", "node@22": "nodejs", "rust": "rustc",
        "go": "go", "gnupg": "gnupg", "icu4c": "icu", "icu4c@76": "icu", "icu4c@77": "icu", "libxml2": "libxml2",
        "sqlite3": "sqlite", "openjdk@21": "openjdk", "postgresql@17": "postgresql", "postgresql@16": "postgresql",
        "redis": "redis", "jpeg-turbo": "libjpeg-turbo", "webp": "libwebp", "pcre2": "pcre2", "xz": "xz",
    ]

    /// The CPE names a Nix `pname` (or Homebrew formula name) matches. The
    /// pname itself is always a candidate (vendor-less), so a CNA that
    /// writes `product: "openssl"` matches `openssl` even without the table.
    public static func cpeProducts(for pname: String, ecosystem: Ecosystem = .nix) -> [CPEProduct] {
        var key = pname.lowercased()
        if ecosystem == .homebrew, let nix = homebrewToNix[key] { key = nix }
        // `python3-minimal` → `python3`, `openssl_3` → `openssl`.
        var candidates = [key]
        if let stripped = key.split(separator: "@").first.map(String.init), stripped != key { candidates.append(stripped) }
        if let stripped = key.split(separator: "_").first.map(String.init), stripped != key { candidates.append(stripped) }
        var out: [CPEProduct] = []
        for c in candidates {
            if let aliases = table[c] { out += aliases }
        }
        out.append(CPEProduct(key))
        var seen = Set<CPEProduct>()
        return out.filter { seen.insert($0).inserted }
    }
}
