#!/usr/bin/env node
// Generates the Homebrew formula (tap) from a release's SHA256SUMS.
//
// VENDORED: poisonzero-com/homebrew-tap carries an identical copy at
// scripts/update-homebrew-formula.js. Its hourly workflow
// .github/workflows/bump.yml (scripts/self-bump.sh) regenerates
// Formula/poisonzero.rb with that copy and pushes it with the tap's own
// GITHUB_TOKEN; the core release workflow no longer touches the tap.
// Keep both copies byte-identical: change one, copy it to the other.
//
// Local use:
//   node scripts/update-homebrew-formula.js 0.2.0 SHA256SUMS Formula/poisonzero.rb
"use strict";
const fs = require("fs");

const [version, sumsPath, outPath] = process.argv.slice(2);
if (!version || !sumsPath || !outPath) {
  console.error("usage: update-homebrew-formula.js <version-ohne-v> <SHA256SUMS> <out.rb>");
  process.exit(1);
}

const sums = {};
for (const line of fs.readFileSync(sumsPath, "utf8").trim().split("\n")) {
  const m = line.trim().match(/^([a-f0-9]{64})\s+\*?(.+)$/);
  if (m) sums[m[2]] = m[1];
}
const need = (file) => {
  if (!sums[file]) { console.error(`fehlt in SHA256SUMS: ${file}`); process.exit(1); }
  return sums[file];
};

const out = `# Homebrew-Formula (CLI) für PoisonZero. \`brew install poisonzero-com/tap/poisonzero\`.
# NICHT von Hand pflegen: wird stündlich vom Tap-Workflow bump.yml regeneriert
# (scripts/update-homebrew-formula.js, Kopie aus dem Haupt-Repo).
class Poisonzero < Formula
  desc "Protects AI agent memory files from poisoning (fail-closed, AI-scored)"
  homepage "https://poisonzero.com"
  version "${version}"
  license :cannot_represent

  on_macos do
    on_arm do
      url "https://poisonzero.com/dl/v#{version}/poisonzero-darwin-arm64"
      sha256 "${need("poisonzero-darwin-arm64")}"
    end
    on_intel do
      url "https://poisonzero.com/dl/v#{version}/poisonzero-darwin-amd64"
      sha256 "${need("poisonzero-darwin-amd64")}"
    end
  end

  on_linux do
    on_arm do
      url "https://poisonzero.com/dl/v#{version}/poisonzero-linux-arm64"
      sha256 "${need("poisonzero-linux-arm64")}"
    end
    on_intel do
      url "https://poisonzero.com/dl/v#{version}/poisonzero-linux-amd64"
      sha256 "${need("poisonzero-linux-amd64")}"
    end
  end

  # Drittanbieter-Lizenz-Attribution (Spec §12: llama.cpp-MIT + Qwen3-Apache-2.0)
  # als eigene Resource — brew lädt + verifiziert sie (SHA-256) und install legt
  # sie unter share/doc ab, damit die Attribution auch über den brew-Weg beim
  # Nutzer landet (nicht nur in .deb/.rpm).
  resource "third-party-licenses" do
    url "https://poisonzero.com/dl/v#{version}/THIRD_PARTY_LICENSES"
    sha256 "${need("THIRD_PARTY_LICENSES")}"
  end

  def install
    # Since RC10 poison0 is the program file; poisonzero is a symlink to it
    # for scripts and old hooks. No p0: brew link would fail on another
    # program's p0 (P0 Security CLI).
    bin.install Dir["poisonzero-*"].first => "poison0"
    bin.install_symlink "poison0" => "poisonzero"
    resource("third-party-licenses").stage do
      doc.install "THIRD_PARTY_LICENSES"
    end
  end

  def caveats
    <<~EOS
      Daemon-Setup (root) separat — im Panel (console.poisonzero.com) eine App anlegen, dann:
        sudo poison0 enroll  (nach Anlegen der enroll-Datei, siehe docs/INSTALL.md)
      Befehl: poison0 (poisonzero bleibt fuer bestehende Skripte). Kurzform p0 nur
      per Hand und nur, wenn der Name frei ist:
        ln -s poison0 "$(brew --prefix)/bin/p0"
      Deinstallieren: Homebrew kann beim Entfernen nichts ausfuehren. Die Claude-Code-
      Hooks zuerst entfernen, sonst blockt Claude Code jeden Tool-Aufruf:
        poison0 remove-agent-integration && brew uninstall poisonzero
    EOS
  end

  test do
    assert_match(/poison(zero|0)/, shell_output("#{bin}/poisonzero --version 2>&1", 0))
    assert_match(/poison(zero|0)/, shell_output("#{bin}/poison0 --version 2>&1", 0))
  end
end
`;

fs.writeFileSync(outPath, out);
console.log(`geschrieben: ${outPath} (v${version})`);
