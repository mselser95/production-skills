// Expo configures Metro for a monorepo by itself (SDK 52+): no watchFolders, no nodeModulesPath, no extraNodeModules here.
const { getDefaultConfig } = require('expo/metro-config');

module.exports = getDefaultConfig(__dirname);
