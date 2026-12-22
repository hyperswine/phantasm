'use strict';

const { workspace } = require('vscode');
const { LanguageClient, TransportKind } = require('vscode-languageclient/node');
let client;

exports.activate = async context => {
  const settings = workspace.getConfiguration('phantasm');
  const server = {
    module: context.asAbsolutePath('server.js'),
    transport: TransportKind.ipc,
    args: ['--compiler=' + settings.get('compilerPath'), '--abi=' + settings.get('abi')]
  };
  client = new LanguageClient('phantasm', 'Phantasm', server, {
    documentSelector: [{ language: 'phantasm', scheme: 'file' },
                       { language: 'phantasm', scheme: 'untitled' }]
  });
  await client.start();
};

exports.deactivate = () => client?.stop();
