cask "local-llm-proxy" do
  version "0.3.0"
  sha256 "4a6f00a5c9c267b4813a72422a197b85aff32ac4adb6125c0b56385b4da8ee73"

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
