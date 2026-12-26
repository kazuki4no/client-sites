#!/bin/bash
# =====================================================
#  公開.command  —  client-sites を自動でGitHubに公開
#  （チーム共有版：アップロード前に自動で最新を取り込みます）
#  3案を入れたフォルダを公開すると、「お試し管理画面のURL」を発行するか聞かれます。
#  発行すると、そのフォルダの中に「お試しURL.txt」として保存します
#  使い方：このファイルをダブルクリックするだけ
# =====================================================

# ---- お試し管理画面の設定 ----
TRIAL_API="https://sugosugi-trial.kazuki4no.workers.dev"   # 中継サーバー
TRIAL_DAYS=14                                              # お試しの期間（日）
TRIAL_COUNT=5                                              # 修正の回数
KEYCHAIN_NAME="sugosugi-admin-key"                         # 管理キーの保存名（Macのキーチェーン）
URL_FILE="お試しURL.txt"                                    # 各フォルダに保存するファイル名（GitHubには上げない）
# ※管理キーは、このファイルにもフォルダにも書きません。
#   client-sites はGitHubで公開されるため、Macのキーチェーンにだけ保存します。

# このスクリプトが置かれている場所（＝client-sitesフォルダ）に移動
cd "$(dirname "$0")"

# =====================================================
#  お試しURLの発行（公開のあとで使う部品）
# =====================================================

# 公開先のURL（https://ユーザー名.github.io/リポジトリ名）を、gitの設定から求める
site_base() {
  local remote owner repo
  remote=$(git remote get-url origin 2>/dev/null)
  owner=$(echo "$remote" | sed -E 's#^(git@github\.com:|https://github\.com/)([^/]+)/.*$#\2#')
  repo=$(echo "$remote" | sed -E 's#^.*/([^/]+)$#\1#; s#\.git$##')
  if [ -n "$owner" ] && [ -n "$repo" ] && [ "$owner" != "$remote" ]; then
    echo "https://$(echo "$owner" | tr 'A-Z' 'a-z').github.io/$repo"
  else
    echo "https://kazuki4no.github.io/client-sites"
  fi
}

# 管理キーを取り出す（なければ聞いて、キーチェーンに保存する）
get_admin_key() {
  ADMIN_KEY=$(security find-generic-password -a "$USER" -s "$KEYCHAIN_NAME" -w 2>/dev/null)
  if [ -z "$ADMIN_KEY" ]; then
    echo "🔑 管理キー（Cloudflareに登録した ADMIN_KEY）を入力してください。"
    echo "   入力した文字は画面に表示されません。入力してEnter："
    read -r -s ADMIN_KEY
    echo ""
    if [ -z "$ADMIN_KEY" ]; then return 1; fi
    security add-generic-password -U -a "$USER" -s "$KEYCHAIN_NAME" -w "$ADMIN_KEY" 2>/dev/null \
      && echo "   このMacに保存しました。次回からは聞かれません。"
    echo ""
  fi
  return 0
}

# お店の名前を、HTMLの目印（<meta name="shop-name" content="…">）から読む
shop_name_of() {
  local folder="$1" f name
  for f in sample1.html recruit1.html; do
    [ -f "$folder/$f" ] || continue
    name=$(grep -o '<meta name="shop-name" content="[^"]*"' "$folder/$f" | head -1 | sed -e 's/^.*content="//' -e 's/"$//')
    if [ -n "$name" ]; then printf '%s' "$name"; return 0; fi
  done
  return 1
}

# 「お試しURL.txt」がGitHubに上がらないようにする（URLを知っている人だけが使えるようにするため）
protect_url_file() {
  if ! grep -qxF "$URL_FILE" .gitignore 2>/dev/null; then
    [ -s .gitignore ] && [ -n "$(tail -c1 .gitignore)" ] && echo "" >> .gitignore
    echo "$URL_FILE" >> .gitignore
  fi
  # 万一すでにGitHubへ上げる対象になっていたら、対象から外す（手元のファイルは残る）
  git rm -r -q --cached --ignore-unmatch -- "*/$URL_FILE" "$URL_FILE" >/dev/null 2>&1
}

# JSONに入れる文字を安全にする
json_escape() {
  printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'
}

# GitHub側のファイルが、手元と同じ内容になるまで待つ
#   $1 = フォルダ名   $2... = ファイル名
wait_published() {
  local folder="$1"; shift
  local base tries f ok
  base=$(site_base)
  echo "⏳ GitHubへの反映を待っています（通常1〜5分。最長15分）"
  tries=0
  while [ $tries -lt 60 ]; do
    ok=1
    for f in "$@"; do
      if ! curl -fsS --max-time 20 "$base/$folder/$f" 2>/dev/null | cmp -s - "$folder/$f"; then
        ok=0; break
      fi
    done
    if [ $ok -eq 1 ]; then
      echo ""
      echo "   反映を確認しました。"
      return 0
    fi
    printf "."
    sleep 15
    tries=$((tries + 1))
  done
  echo ""
  return 1
}

# お試しURLを1つ発行する
#   $1 = お店の名前  $2 = フォルダ名  $3 = 種類の表示名  $4 = files のJSON
issue_one() {
  local name="$1" folder="$2" label="$3" files="$4" body res url err
  body="{\"name\":\"$(json_escape "$name")\",\"folder\":\"$folder\",\"files\":$files,\"days\":$TRIAL_DAYS,\"count\":$TRIAL_COUNT}"
  res=$(curl -sS --max-time 30 -X POST "$TRIAL_API/api/admin/shop" \
    -H "content-type: application/json" -H "x-admin-key: $ADMIN_KEY" -d "$body" 2>&1)
  url=$(printf '%s' "$res" | grep -o '"url":"[^"]*"' | head -1 | sed -e 's/^"url":"//' -e 's/"$//')
  if [ -n "$url" ]; then
    echo "   ✅ $label： $url"
    FOLDER_ISSUED="${FOLDER_ISSUED}${FOLDER_ISSUED:+
}${label}
${url}
"
    ISSUED="${ISSUED}${ISSUED:+
}${label}：${url}"
    LAST_URL="$url"
    ISSUED_COUNT=$((ISSUED_COUNT + 1))
    return 0
  fi
  err=$(printf '%s' "$res" | grep -o '"error":"[^"]*"' | head -1 | sed -e 's/^"error":"//' -e 's/"$//')
  echo "   ❌ $label の発行に失敗しました： ${err:-$res}"
  if printf '%s' "$err" | grep -q "管理キー"; then
    security delete-generic-password -a "$USER" -s "$KEYCHAIN_NAME" >/dev/null 2>&1
    echo "      保存していた管理キーを消しました。もう一度このファイルを実行して、入力し直してください。"
  fi
  return 1
}

# フォルダ1つぶんの発行（ホームページ・採用ページがあれば両方）
issue_folder() {
  local folder="$1" name ans has_site=0 has_recruit=0 files_wait=""
  if ! printf '%s' "$folder" | grep -Eq '^[A-Za-z0-9._-]+$'; then
    echo "⚠️  フォルダ名「$folder」は使えません（半角英数字とハイフンだけにしてください）。"
    return 1
  fi
  [ -f "$folder/sample1.html" ] && has_site=1
  [ -f "$folder/recruit1.html" ] && has_recruit=1
  if [ $has_site -eq 0 ] && [ $has_recruit -eq 0 ]; then
    echo "⚠️  「$folder」の中に sample1.html も recruit1.html も見つかりません。発行をやめます。"
    return 1
  fi

  echo "--------------------------------------"
  echo "📁 $folder"
  if [ -f "$folder/$URL_FILE" ]; then
    echo "   このフォルダは、すでにお試しURLを発行済みです（前のURLには、作り直す前のページが残っています）。"
    printf "   新しいURLを発行し直しますか？（発行するならそのままEnter。しないなら n を入力してEnter）: "
    read -r ans
    if [ "$ans" = "n" ] || [ "$ans" = "N" ]; then return 0; fi
  fi
  name=$(shop_name_of "$folder")
  if [ -n "$name" ]; then
    echo "   お店の名前：$name"
  else
    printf "   管理画面に出すお店の名前（そのままEnterで「%s」）: " "$folder"
    read -r name
    [ -z "$name" ] && name="$folder"
  fi

  # 反映待ちの対象と、発行する内容を決める
  local site_files="" recruit_files="" site_label="" recruit_label=""
  if [ $has_site -eq 1 ]; then
    if [ -f "$folder/sample2.html" ] && [ -f "$folder/sample3.html" ]; then
      site_files='{"A":"sample1.html","B":"sample2.html","C":"sample3.html"}'
      site_label="ホームページ（3案）"; files_wait="$files_wait sample1.html sample2.html sample3.html"
    else
      site_files='{"A":"sample1.html"}'
      site_label="ホームページ（1ページ）"; files_wait="$files_wait sample1.html"
    fi
  fi
  if [ $has_recruit -eq 1 ]; then
    if [ -f "$folder/recruit2.html" ] && [ -f "$folder/recruit3.html" ]; then
      recruit_files='{"A":"recruit1.html","B":"recruit2.html","C":"recruit3.html"}'
      recruit_label="採用ページ（3案）"; files_wait="$files_wait recruit1.html recruit2.html recruit3.html"
    else
      recruit_files='{"A":"recruit1.html"}'
      recruit_label="採用ページ（1ページ）"; files_wait="$files_wait recruit1.html"
    fi
  fi

  # shellcheck disable=SC2086
  if ! wait_published "$folder" $files_wait; then
    echo "⚠️  15分待ちましたが、GitHub側がまだ手元と同じ内容になっていません。"
    echo "    古い内容のまま発行すると、管理画面に古いページが出てしまいます。"
    printf "    それでも発行しますか？（発行するなら y を入力してEnter。やめるならそのままEnter）: "
    read -r ans
    [ "$ans" = "y" ] || [ "$ans" = "Y" ] || return 1
  fi

  FOLDER_ISSUED=""
  [ -n "$site_files" ] && issue_one "$name" "$folder" "$site_label" "$site_files"
  [ -n "$recruit_files" ] && issue_one "$name" "$folder" "$recruit_label" "$recruit_files"

  # フォルダの中に、お試しURLを保存する（すでにあれば、下に追記する）
  if [ -n "$FOLDER_ISSUED" ]; then
    local again=0
    [ -f "$folder/$URL_FILE" ] && again=1
    {
      if [ $again -eq 1 ]; then echo ""; echo "======================================"; fi
      echo "$name 様　お試し管理画面のURL"
      echo "発行日：$(date "+%Y-%m-%d %H:%M")　／　期間 ${TRIAL_DAYS}日・修正 ${TRIAL_COUNT}回・トップ写真 3回"
      if [ $again -eq 1 ]; then echo "※ページを作り直したため、発行し直しました。これより上のURLは、古いページのままです。"; fi
      echo ""
      echo "$FOLDER_ISSUED"
      if [ $again -eq 0 ]; then echo "※このファイルはGitHubには公開されません（このMacの中だけにあります）。"; fi
    } >> "$folder/$URL_FILE"
    echo "   📄 $folder/$URL_FILE に保存しました。"
    SAVED_IN="${SAVED_IN} $folder"
  fi
  return 0
}

# 発行の入口
#   $1 = 今回の公開で変更があったフォルダ（改行区切り。なければ空）
issue_trial_urls() {
  local changed="$1" folders="" f ans
  ISSUED=""; LAST_URL=""; ISSUED_COUNT=0; SAVED_IN=""

  # 今回変更があり、3案（または1ページ）が入っているフォルダを候補にする
  for f in $changed; do
    if [ -f "$f/sample1.html" ] || [ -f "$f/recruit1.html" ]; then
      folders="$folders $f"
    fi
  done

  if [ -z "$folders" ]; then
    return 0   # 今回は、3案の入ったフォルダに変更なし。何も聞かずに終わる
  fi

  echo ""
  echo "======================================"
  echo "  お試し管理画面のURLを発行"
  echo "======================================"
  # まだ発行していないフォルダと、発行済みのフォルダに分ける
  local fresh="" done_before=""
  for f in $folders; do
    if [ -f "$f/$URL_FILE" ]; then done_before="$done_before $f"; else fresh="$fresh $f"; fi
  done
  if [ -n "$fresh" ]; then
    echo "今回公開したフォルダ：$fresh"
    printf "お試しURLを発行しますか？（発行するならそのままEnter。しないなら n を入力してEnter）: "
    read -r ans
    if [ "$ans" = "n" ] || [ "$ans" = "N" ] || [ "$ans" = "ｎ" ]; then
      echo "発行しませんでした。"
      fresh=""
    fi
    echo ""
  fi
  # 発行済みのフォルダは、フォルダごとに「発行し直すか」を聞く
  folders="$fresh $done_before"
  if [ -z "$(echo $folders)" ]; then return 0; fi

  get_admin_key || { echo "管理キーが入力されなかったので、発行をやめます。"; return 0; }

  for f in $folders; do
    issue_folder "$f"
  done

  if [ -n "$ISSUED" ]; then
    echo ""
    echo "======================================"
    echo "✅ お試しURLを発行しました（期間 ${TRIAL_DAYS}日・修正 ${TRIAL_COUNT}回・写真 3回）"
    echo "======================================"
    echo "$ISSUED"
    echo ""
    echo "📄 それぞれのフォルダの中の「$URL_FILE」に保存しました：$SAVED_IN"
    if [ "$ISSUED_COUNT" -eq 1 ]; then
      printf '%s' "$LAST_URL" | pbcopy 2>/dev/null && echo "📋 URLもコピーしました。LINEの文面にそのまま貼り付けられます。"
    fi
  fi
}

# =====================================================
#  ここから公開の処理
# =====================================================

echo "======================================"
echo "  サイト公開ツール（チーム共有版）"
echo "======================================"
echo ""
echo "作業フォルダ: $(pwd)"
echo ""

# gitリポジトリかどうか確認
if [ ! -d ".git" ]; then
  echo "⚠️  ここはgitリポジトリではないようです。"
  echo "    このファイルは client-sites フォルダの中に置いてください。"
  echo ""
  echo "（Enterキーで閉じます）"
  read
  exit 1
fi

# --- 1. 自分の変更を先に保存（コミット）する ---
protect_url_file
CHANGED_FOLDERS=""
if [ -n "$(git status --porcelain)" ]; then
  echo "📂 以下の変更を公開します："
  echo "--------------------------------------"
  git status --short
  echo "--------------------------------------"
  echo ""
  NOW=$(date "+%Y-%m-%d %H:%M")
  git add -A
  # 今回変更があったフォルダを覚えておく（お試しURLの発行で使う）
  CHANGED_FOLDERS=$(git diff --cached --name-only -z | tr '\0' '\n' | grep '/' | cut -d/ -f1 | grep -E '^[A-Za-z0-9._-]+$' | sort -u)
  git commit -m "サイト更新 $NOW"
  echo ""
else
  echo "📭 新しい変更はありません（他の人の更新の取り込みだけ行います）。"
  echo ""
fi

# --- 2. 先にGitHubの最新を取り込む（他の人の更新を反映） ---
echo "🔄 他のメンバーの最新を取り込み中..."
if ! git pull --no-edit --no-rebase; then
  echo ""
  echo "⚠️  取り込み中に問題が発生しました（コンフリクトの可能性）。"
  echo "    同じファイルを複数人が同時に編集した場合に起きます。"
  echo "    この画面をスクショして相談してください。"
  echo ""
  echo "（Enterキーで閉じます）"
  read
  exit 1
fi
echo ""

# --- 3. アップロード（push） ---
echo "⏳ GitHubにアップロード中..."
echo ""
if git push; then
  echo ""
  echo "======================================"
  echo "✅ 公開が完了しました！"
  echo "======================================"
  echo ""
  echo "数分後、以下の形のURLで見られるようになります："
  echo "  $(site_base)/（フォルダ名）/（ファイル名）"
  echo ""
  echo "※ 反映に5〜10分かかることがあります。404の場合は少し待って再読み込みしてください。"

  # --- 4. お試し管理画面のURLを発行（3案の入ったフォルダに変更があったときだけ） ---
  issue_trial_urls "$CHANGED_FOLDERS"
else
  echo ""
  echo "❌ アップロードに失敗しました。"
  echo "   ネット接続、またはGitHubのログイン設定を確認してください。"
  echo "   解決しない場合は、この画面をスクショして相談してください。"
fi

echo ""
echo "（Enterキーで閉じます）"
read