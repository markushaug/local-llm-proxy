cask "local-llm-proxy" do
  version "0.1.0"
  sha256 "c02e94498e796e03a12f2fda126bf63b9f9e732b8feb30f9682d71f4123f9c13"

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
