#
# Homebrew Formula for curl + quiche
# Based on https://github.com/Homebrew/homebrew-core/blob/HEAD/Formula/curl.rb
# Forked from https://github.com/junkurihara/homebrew-cloudflare/blob/master/curl.rb
#
# brew install -s <url of curl.rb>
#
# You can add --HEAD if you want to build curl from git master (recommended)
#
# For more information, see https://developers.cloudflare.com/http3/tutorials/curl-brew
#
class Curl < Formula
  desc "Get a file from an HTTP, HTTPS or FTP server with HTTP/3 support using quiche"
  homepage "https://curl.se"
  license "curl"

  stable do
    url "https://curl.se/download/curl-8.24.0.tar.bz2"
    mirror "https://github.com/curl/curl/releases/download/curl-8_24_0/curl-8.24.0.tar.bz2"
    sha256 "ceb3210eb2fb7b7fe7f461fb128da4eb7e71214717d7418ecfd01149041e7822"
  end

  livecheck do
    url "https://curl.se/download/"
    regex(/href=.*?curl[._-]v?(.*?)\.t/i)
  end

  head do
    url "https://github.com/curl/curl.git"
  end

  keg_only :provided_by_macos

  depends_on "autoconf" => :build
  depends_on "automake" => :build
  depends_on "libtool" => :build
  depends_on "cmake" => :build
  depends_on "pkg-config" => :build
  depends_on "rust" => :build
  depends_on "brotli"
  depends_on "libidn2"
  depends_on "libnghttp2"
  depends_on "libpsl"
  depends_on "libssh2"
  depends_on "openldap"
  depends_on "zstd"

  uses_from_macos "krb5"
  uses_from_macos "zlib"

  resource "quiche" do
    url "https://github.com/cloudflare/quiche.git",
        tag:      "0.30.1",
        revision: "7ccccc7b7f4bd4ec6bc70219fdbe491024f5cb0b"
  end

  def install
    # Build with quiche:
    #   https://github.com/curl/curl/blob/master/docs/HTTP3.md#quiche-version
    quiche = buildpath/"quiche/quiche"
    resource("quiche").stage quiche.parent
    cd "quiche" do
      # Build static libs only
      inreplace "quiche/Cargo.toml", /^crate-type = .*/, "crate-type = [\"staticlib\"]"

      system "cargo", "build",
                      "--release",
                      "--package=quiche",
                      "--features=ffi,pkg-config-meta,qlog"

      # Cargo 1.100+ places build script output under build/<pkg>/<hash>/out,
      # while older Cargo uses build/<pkg>-<hash>/out.
      boringssl_out_dirs = Pathname.glob("target/release/build/boring-sys{-*,/*}/out")
      # boring-sys 5.x vendors BoringSSL headers under boringssl/include,
      # while boring-sys 4.x uses boringssl/src/include.
      boringssl_out, boringssl_include = boringssl_out_dirs.filter_map do |path|
        include_dir = [path/"boringssl/include", path/"boringssl/src/include"].find do |dir|
          (dir/"openssl/ssl.h").exist?
        end
        libs_exist = (path/"build/libcrypto.a").exist? && (path/"build/libssl.a").exist?
        [path, include_dir] if include_dir && libs_exist
      end.first
      raise "BoringSSL build output not found" if boringssl_out.nil?

      boringssl = quiche.parent/"target/release/boringssl"
      (boringssl/"include").install boringssl_include/"openssl"
      (boringssl/"lib").install boringssl_out/"build/libcrypto.a", boringssl_out/"build/libssl.a"
    end

    system "autoreconf", "-fi"

    # brotli and zstd are requested explicitly because curl's configure only consults pkg-config
    # for them when the options are given, and otherwise silently builds without them.
    args = %W[
      --with-openssl=#{quiche.parent}/target/release/boringssl
      --with-quiche=#{quiche.parent}/target/release
      --prefix=#{prefix}
      --with-default-ssl-backend=openssl
      --disable-debug
      --disable-dependency-tracking
      --disable-silent-rules
      --with-brotli
      --with-zstd
      --with-libidn2
      --with-libssh2
      --with-libpsl
      --enable-alt-svc
      --with-zsh-functions-dir=#{zsh_completion}
      --with-fish-functions-dir=#{fish_completion}
    ]

    # BoringSSL bundled with boring-sys 5.x needs the C++ runtime to link libssl.a.
    args << if OS.mac?
      "LIBS=-lc++"
    else
      "LIBS=-lstdc++"
    end

    # On macOS, verify against the system trust store via Apple SecTrust instead of a fixed CA
    # bundle: /etc/ssl/cert.pem (also BoringSSL's fallback store) lacks some newer roots.
    # Elsewhere, keep configure's CA bundle auto-detection, since BoringSSL's fallback path
    # (/etc/ssl/cert.pem) does not exist on many Linux distributions.
    args += if OS.mac?
      %w[
        --without-ca-bundle
        --without-ca-path
        --with-ca-fallback
        --with-apple-sectrust
        --with-gssapi
      ]
    else
      ["--with-gssapi=#{Formula["krb5"].opt_prefix}"]
    end

    system "./configure", *args
    system "make"
    system "make", "install"
    system "make", "install", "-C", "scripts"
    libexec.install "scripts/mk-ca-bundle.pl"
  end

  test do
    # Fetch the curl tarball and see that the checksum matches.
    # This requires a network connection, but so does Homebrew in general.
    filename = (testpath/"test.tar.gz")
    system "#{bin}/curl", "-L", stable.url, "-o", filename
    filename.verify_checksum stable.checksum

    system libexec/"mk-ca-bundle.pl", "test.pem"
    assert_predicate testpath/"test.pem", :exist?
    assert_predicate testpath/"certdata.txt", :exist?
  end
end
