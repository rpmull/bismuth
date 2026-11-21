// VS Code client for bils, the Bismuth language server.
const vscode = require("vscode");
const { LanguageClient } = require("vscode-languageclient/node");

let client;

function serverOptions() {
  const cfg = vscode.workspace.getConfiguration("bismuth");
  const command = cfg.get("server.path") || "bils";
  const args = cfg.get("server.args") || [];
  return { run: { command, args }, debug: { command, args: [...args, "--log", "-"] } };
}

async function start(context) {
  const cfg = vscode.workspace.getConfiguration("bismuth");
  client = new LanguageClient("bismuth", "Bismuth", serverOptions(), {
    documentSelector: [{ scheme: "file", language: "bismuth" }],
    initializationOptions: { lint: cfg.get("lint"), target: cfg.get("target") || "" },
    synchronize: {
      configurationSection: "bismuth",
      fileEvents: vscode.workspace.createFileSystemWatcher("**/*.bi"),
    },
  });
  try {
    await client.start();
  } catch (err) {
    vscode.window.showErrorMessage(
      `Bismuth: could not start the language server (${err.message}). ` +
        "bils comes with bic: install bic (bic install puts bils beside it on your PATH), or set bismuth.server.path."
    );
  }
}

exports.activate = async function (context) {
  context.subscriptions.push(
    vscode.commands.registerCommand("bismuth.restartServer", async () => {
      if (client) await client.stop();
      await start(context);
    })
  );
  await start(context);
};

exports.deactivate = function () {
  return client ? client.stop() : undefined;
};
