# Snake (PocketBasic)

PocketBasic(pocbc)で作ったスマホ向けスネークゲーム。

- 盤面をスワイプ / 下の十字ボタンで向きを変える(真ん中 `II` で一時停止)
- リンゴを食べると +10 点・長くなる・だんだん速くなる。壁か自分に当たるとゲームオーバー
- ベストスコアは端末に保存。戻る操作はプレイ中なら一時停止

## Codespaces で APK を作る

```
./build-apk.sh
```

`dist/snake-debug.apk` ができます。

## PC で動かす

```
pocbc run --web                                     # ブラウザ(矢印キー / WASD / Space)
pocbc run --fast --frames 400 --script input.script # 自動プレイ
```
