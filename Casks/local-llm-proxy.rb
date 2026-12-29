cask "local-llm-proxy" do
  version "0.1.0"
  sha256 "0f09f923147bfd5d16051ca540af10638d4e84d906a8e7797891f3031baa8247"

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

  uninstall quit: "local.llmp.companion"

  zap trash: [
    "~/.local-llm-proxy",
    "~/Library/LaunchAgents/local.llmp.companion.plist",
  ]
end
