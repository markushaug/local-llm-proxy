cask "local-llm-proxy" do
  version "0.2.0"
  sha256 "2842dee4eab01771635de3a9bab2fdc5fbe4df4a30ba42cd325d97455ed798df"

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
