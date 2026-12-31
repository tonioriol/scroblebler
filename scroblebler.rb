cask "scroblebler" do
  version "1.7.0"
  sha256 "7d1beb84671f052de6f8b02b562b837f1fd2b989b61d95edcad6d58897c71f74"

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
