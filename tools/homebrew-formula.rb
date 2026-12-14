# Source of the glnarayanan/homebrew-harbor formula. tools/release.sh fills @URL@ and @SHA256@ and publishes it.
class Writewake < Formula
  desc "SSD health and disk-write tracking for Apple silicon Macs"
  homepage "https://writewake.com"
  url "@URL@"
  sha256 "@SHA256@"
  license "MIT"

  depends_on arch: :arm64
  depends_on macos: :sequoia
  depends_on "smartmontools"

  def install
    bin.install "writewake"
  end

  def caveats
    <<~EOS
      History lives in ~/Library/Application Support/writewake and survives uninstall.
      If you staged the experimental pilot agent (com.writewake.monitor), stop it first:
        launchctl bootout gui/$(id -u)/com.writewake.monitor
      Then start the background watcher:
        brew services start writewake
    EOS
  end

  service do
    run [opt_bin/"writewake", "watch", "--quiet", "--launchd"]
    environment_variables PATH: std_service_path_env
    # --launchd exits 0 on refusals (another watcher, storage limit), so they stay stopped.
    # It exits 75 after brew upgrade replaces the executable, and crashes exit nonzero: both restart.
    keep_alive successful_exit: false
    process_type :background
    # No log file: Homebrew logs are world-readable, and watcher errors can name local paths.
  end

  test do
    assert_equal "writewake #{version}", shell_output("#{bin}/writewake --version").strip
  end
end
