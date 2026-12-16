# Scrimの配布ビルド

1. `main` を最新にし、`Resources/Scrim/Info.plist` の版番号・ビルド番号とリリースノートを更新する。
2. Developer ID Application証明書と、Keychainに保存した `notarytool` のプロファイルを指定して、次のスクリプトを実行する。

   ```sh
   SIGNING_IDENTITY='Developer ID Application: SATOSHI SUZUKI (4LPTZP2QZM)' \
   NOTARY_PROFILE='SupportinoNotary' ./scripts/prepare-scrim-release.sh
   ```

3. スクリプトはXCTest、Releaseビルド、Developer ID署名、Apple公証、チケット添付を順に行う。`build/Scrim.app` は毎回空のバンドルから組み立て、署名前にローカルの拡張属性を除く。
4. `scripts/package-scrim-release.sh` が、拡張属性・AppleDoubleの `._` ファイルを含まない `build/Scrim-<version>.zip` と `SHA256SUMS-<version>.txt` を作る。展開後の署名、公証チケット、Gatekeeper判定も確認する。macOS 27.2.1では `._` を含む以前のZIPが「破損」と表示されたため、この梱包方法を必須とする。
5. 正式な配布にする前に、候補ZIPをApple Silicon搭載のmacOS 27へ渡し、Safariからダウンロードして展開・起動する。ローカルMacのGatekeeper判定だけでは別のmacOSでの起動を保証できない。
6. ZIPとチェックサムをGitHub Releaseに添付し、公開URLから取り直したZIPのSHA-256と、アーカイブに `._` がないことを確認する。

Apple公証の結果は `build/notary-<version>.json` に保存する。秘密情報はログやリポジトリに保存しない。
