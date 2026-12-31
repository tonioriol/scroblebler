cask "scroblebler" do
  version "1.6.0"
  sha256 "4ef01d76e482b40d698e53a2a173d750d647950455b651aa11f1c810f1a18d87"

  url "https://github.com/tonioriol/scroblebler/releases/download/v#{version}/Scroblebler-v#{version}.zip"
  name "Scroblebler"
  desc "Menu bar scrobbler for Last.fm, ListenBrainz and Libre.fm"
  homepage "https://github.com/tonioriol/scroblebler"

  livecheck do
    url :url
    strategy :github_latest
  end

  auto_updates true
  depends_on :macos

  app "Scroblebler.app"

  zap trash: [
    "~/Library/Application Support/Scroblebler",
    "~/Library/Caches/com.tonioriol.scroblebler",
    "~/Library/HTTPStorages/com.tonioriol.scroblebler",
    "~/Library/HTTPStorages/com.tonioriol.scroblebler.binarycookies",
    "~/Library/Logs/Scroblebler",
    "~/Library/Preferences/com.tonioriol.scroblebler.plist",
    "~/Library/WebKit/com.tonioriol.scroblebler",
  ]
end
