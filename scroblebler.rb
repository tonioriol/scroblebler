cask "scroblebler" do
  version "1.9.0"
  sha256 "74e791bf44e05b051f30a9b417e025ce53dc331cef6edb9a0bc055545e1d1197"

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
