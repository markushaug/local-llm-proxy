cask "local-llm-proxy" do
  version "0.3.0"
  sha256 "f283cca1bd5d0cd3f1a11afdab5b79ee47bf3c54b1c555af0c7152f7d1c12288"

  url "https://github.com/markushaug/local-llm-proxy/releases/download/v#{version}/LocalLLMProxy-v#{version}-macos-arm64.zip"
  name "Local LLM Proxy"
  desc "Loopback AI gateway with Keychain secrets, virtual tokens, and quotas"
  homepage "https://github.com/markushaug/local-llm-proxy"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "LocalLLMProxy.app"
  binary "#{appdir}/LocalLLMProxy.app/Contents/Resources/runtime/bin/llmp.mjs", target: "llmp"

  postflight_steps do
    run "/usr/bin/xattr",
        args:         ["-dr", "com.apple.quarantine", "LocalLLMProxy.app"],
        chdir:        :appdir,
        must_succeed: false
  end

  uninstall quit: "com.haugmarkus.local-llm-proxy"

  zap trash: [
    "~/.local-llm-proxy",
    "~/Library/LaunchAgents/com.haugmarkus.local-llm-proxy.plist",
  ]
end
