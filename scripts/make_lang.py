#!/usr/bin/env python3
"""Generate forgejo.lang for the TOS App Center (26 locales, English fill)."""
NAME_EN = "Forgejo Git Server"
AUTHOR = "ericbyz"
DESC_EN = (
    "Self-hosted git service (soft fork of Gitea): repositories, issues, pull "
    "requests, wiki and actions with a clean web UI at http://<NAS>:18251. "
    "Bundled sqlite — zero external database. Ships a vendored git 2.34.1 "
    "(standard Debian paths) because the TOS base system has no git. First "
    "visit opens the install wizard (admin account + database in two clicks). "
    "Packaged unmodified from upstream forgejo/forgejo v17.0.2 (AGPL-3.0)."
)
NOTE_EN = "1. Repackaged upstream forgejo/forgejo v17.0.2 (AGPL-3.0) unmodified for TOS; vendored git 2.34.1 (Ubuntu jammy) included; UI port 18251."
NOTE_ZH = "1. 将上游 forgejo/forgejo v17.0.2(AGPL-3.0)原样封装为 TOS 应用;内置 vendored git 2.34.1(Ubuntu jammy);管理界面端口 18251。"

PRIMARY = [
    ("zh-cn", "Forgejo Git 服务器",
     "自托管 git 服务(Gitea 软分叉):代码仓库、Issue、PR、Wiki 与 Actions,Web 界面 "
     "http://<NAS>:18251。内置 sqlite,零外部数据库;随包附带 vendored git 2.34.1"
     "(TOS 基座无 git)。首次访问进入安装向导(管理员账号+数据库两步完成)。"
     "上游原样封装(AGPL-3.0)。"),
    ("zh-hk", "Forgejo Git 服務器",
     "自託管 git 服務(Gitea 軟分叉):代碼倉庫、Issue、PR、Wiki 與 Actions,Web 界面 "
     "http://<NAS>:18251。內置 sqlite,零外部數據庫;隨包附帶 vendored git 2.34.1"
     "(TOS 基座無 git)。首次訪問進入安裝嚮導(管理員賬號+數據庫兩步完成)。"
     "上游原樣封裝(AGPL-3.0)。"),
]

ORDER = ["zh-cn", "zh-hk", "en-us", "ko-kr", "ja-jp", "de-de", "fr-fr", "it-it",
         "es-es", "hu-hu", "pl-pl", "tr-tr", "ru-ru", "pt-pt", "cs-cz", "da-dk",
         "nl-nl", "nb-no", "sv-se", "el-gr", "ro-ro", "th-th", "vi-vn", "id-id",
         "ar-sa", "he-il"]

NATIVE = {
    "ja-jp": "セルフホスト Git サービス(Gitea のソフトフォーク):リポジトリ、Issue、PR、Wiki、Actions を Web UI http://<NAS>:18251 で提供。sqlite 内蔵で外部 DB 不要。TOS ベースに git が無いため vendored git 2.34.1 を同梱。初回アクセスでインストールウィザード(管理者+DB)。上流無改修(AGPL-3.0)。",
    "ko-kr": "셀프호스트 Git 서비스(Gitea 소프트 포크): 저장소, 이슈, PR, 위키, 액션을 웹 UI http://<NAS>:18251 로 제공. sqlite 내장, 외부 DB 불필요. TOS 베이스에 git 이 없어 vendored git 2.34.1 포함. 첫 방문 시 설치 마법사(관리자+DB). 업스트림 무수정 패키징(AGPL-3.0).",
    "de-de": "Self-hosted Git-Service (Soft-Fork von Gitea): Repositories, Issues, Pull Requests, Wiki und Actions im Web-UI http://<NAS>:18251. Mitgebundenes sqlite — keine externe Datenbank. Bringt ein vendored git 2.34.1 mit (TOS-Basis hat kein git). Beim ersten Besuch öffnet sich der Installationsassistent. Upstream unverändert (AGPL-3.0).",
    "fr-fr": "Service git auto-hébergé (soft fork de Gitea) : dépôts, tickets, PR, wiki et actions dans une interface web http://<NAS>:18251. sqlite intégré — aucune base externe. Embarque un git 2.34.1 vendu (la base TOS n'a pas de git). Le premier accès ouvre l'assistant d'installation. Amont intact (AGPL-3.0).",
    "es-es": "Servicio git autoalojado (soft fork de Gitea): repositorios, issues, PRs, wiki y acciones en la interfaz web http://<NAS>:18251. sqlite integrado, sin base de datos externa. Incluye un git 2.34.1 empaquetado (la base TOS no trae git). La primera visita abre el asistente de instalación. Upstream intacto (AGPL-3.0).",
    "ru-ru": "Самостоятельно размещаемый git-сервис (софт-форк Gitea): репозитории, задачи, PR, wiki и actions через веб-интерфейс http://<NAS>:18251. Встроенный sqlite — внешняя БД не нужна. Включён vendored git 2.34.1 (в базе TOS нет git). При первом входе запускается мастер установки. Оригинал без изменений (AGPL-3.0).",
}

def main(out_path):
    lines = []
    for loc in ORDER:
        name, desc = NAME_EN, NATIVE.get(loc, DESC_EN)
        for l, n, d in PRIMARY:
            if l == loc:
                name, desc = n, d
                break
        note = NOTE_ZH if loc in ("zh-cn", "zh-hk") else NOTE_EN
        lines += [f"[{loc}]", f'name = "{name}"', f'auth = "{AUTHOR}"',
                  f'descript = "{desc}"', f'note = "{note}"', ""]
    open(out_path, "w", encoding="utf-8", newline="\n").write("\n".join(lines))
    print("wrote", out_path, len(ORDER), "locales")

if __name__ == "__main__":
    main("forgejo-git.lang")
