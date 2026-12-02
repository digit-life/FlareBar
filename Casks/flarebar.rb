cask "flarebar" do
  version "0.5.2"
  sha256 "642bd61c1f6e4de5bab25292dac874b67e219c3338e79b278e747bef471aa79d"

  url "https://github.com/digit-life/FlareBar/releases/download/v#{version}/FlareBar-#{version}.zip"
  name "FlareBar"
  desc "Cloudflare Pages menubar for macOS"
  homepage "https://github.com/digit-life/FlareBar"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: ">= :sonoma"
  depends_on arch: :arm64

  app "FlareBar.app"
end
