cask "scroblebler" do
  version "1.8.0"
  sha256 "2805489df33c3fbacf2d5209df6b711eebaaf68a5841385cbb69c14f2b8585f7"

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
