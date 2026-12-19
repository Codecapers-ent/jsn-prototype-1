// node:sea in a program that is not a single executable application: isSea gives false,
// and the asset functions check their arguments, then throw
// ERR_NOT_IN_SINGLE_EXECUTABLE_APPLICATION.

import * as sea from "node:sea";
import { getAssetKeys } from "node:sea";

console.log(Object.keys(sea), sea.isSea(), getAssetKeys === sea.default.getAssetKeys);
const attempts = [
  () => sea.getAsset("config.json"),
  () => sea.getAsset("config.json", "utf8"),
  () => sea.getAsset("config.json", 8),
  () => sea.getRawAsset(),
  () => sea.getAssetAsBlob("logo.png"),
  () => sea.getAssetKeys(),
];
for (const attempt of attempts) {
  try {
    attempt();
  } catch (error) {
    console.log(error.name, error.code, error.message);
  }
}
