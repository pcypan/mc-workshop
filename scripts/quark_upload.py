"""把本地文件上传到夸克网盘指定目录。

用法：
    python scripts/quark_upload.py --config <config.json> --dest /MC模组汉化器 file1 [file2 ...]

config.json 就是夸克 MCP（quark-nd-mcp）的配置，只需一个 "cookie" 字段。
上传协议与 MCP 代理里修复过的实现一致（upload/pre 强制 md5+sha1、分片需
upload/auth 换 OSS 签名、完成分片要透传 x-oss-callback，commit 接口已下线）。
token 只从配置文件读，不出现在命令行与日志里。
"""
import argparse
import base64
import hashlib
import json
import mimetypes
import os
import re
import sys
import time
import urllib.error
import urllib.request
from email.utils import formatdate

BASE = "https://drive-pc.quark.cn/1/clouddrive"
PR = "?pr=ucpro&fr=pc&uc_param_str="
UA_OSS = "aliyun-sdk-js/6.6.1 Chrome 98.0.4758.80 on Windows 10 64-bit"
BROWSER_UA = (
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"
)

COOKIE = ""
# 夸克上传接口直连；本机代理会拦截 OSS 直链，故关闭代理。
_opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def _force_utf8_stdout() -> None:
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(encoding="utf-8", errors="replace")
        except (AttributeError, ValueError):
            pass


_force_utf8_stdout()


def api(path, data=None, method="POST", params=""):
    url = BASE + path + PR + params
    body = json.dumps(data).encode() if data is not None else None
    req = urllib.request.Request(url, data=body, method=method, headers={
        "Cookie": COOKIE,
        "User-Agent": BROWSER_UA,
        "Content-Type": "application/json",
        "Accept": "application/json, text/plain, */*",
        "Origin": "https://pan.quark.cn",
        "Referer": "https://pan.quark.cn/",
    })
    try:
        with _opener.open(req, timeout=60) as r:
            return json.loads(r.read().decode())
    except urllib.error.HTTPError as e:
        return {"_http_error": e.code,
                "_body": " ".join(e.read().decode(errors="replace").split())[:300]}


def list_dir(pdir_fid="0"):
    q = ("&pdir_fid=%s&_page=1&_size=200&_fetch_banner=0&_fetch_share=0"
         "&_fetch_total=1&_sort=file_type:asc,updated_at:desc" % pdir_fid)
    return api("/file/sort", None, "GET", q)


def _clean_dest(dest: str) -> str:
    """把 Git Bash 误改写的本地目录前缀剥掉，还原成网盘路径。

    合法输入是 `/MC模组汉化器` 或 `MC模组汉化器`；被 MSYS 转换后会变成
    `D:/xxx/PortableGit/MC模组汉化器`（盘符 + 本地目录 + 原名）。还原规则：
    以盘符开头且含 `/PortableGit/` 的，取 PortableGit 之后的部分；
    其余只做首尾斜杠规整。
    """
    d = (dest or "").replace("\\", "/").strip()
    if re.match(r"^[A-Za-z]:", d):
        m = re.search(r"/PortableGit/(.+)$", d)
        if m:
            d = m.group(1)
        else:
            # 其它盘符前缀（真本地路径）不当作网盘路径，直接报错更安全。
            raise RuntimeError("dest 参数像本地路径（%s），请传网盘路径如 /MC模组汉化器" % dest)
    d = d.strip("/")
    return "/" + d if d else "/"


def resolve_path(dest_path):
    cur = "0"
    for name in [p for p in dest_path.strip("/").split("/") if p]:
        lst = (list_dir(cur).get("data") or {}).get("list") or []
        hit = next((x for x in lst if x.get("file_name") == name), None)
        if not hit:
            raise RuntimeError("目标目录不存在: %s" % name)
        cur = hit["fid"]
    return cur


def now_gmt():
    return formatdate(timeval=None, localtime=False, usegmt=True)


def get_auth_key(pre, auth_meta):
    r = api("/file/upload/auth", {"auth_info": pre["auth_info"],
                                  "auth_meta": auth_meta,
                                  "task_id": pre["task_id"]})
    key = (r.get("data") or {}).get("auth_key")
    if not key:
        raise RuntimeError("upload/auth 被拒: %s" % json.dumps(r, ensure_ascii=False)[:200])
    return key


def do_upload(local_path, dest_path):
    if not os.path.isfile(local_path):
        raise RuntimeError("本地文件不存在: %s" % local_path)
    # 路径是相对给 Git Bash 用的（/c/... 或 /e/...），Python 的 os.path 不认，
    # 先自己转成 Windows 绝对路径；已带盘符的（E:\...）原样使用。
    local_path = os.path.abspath(local_path)
    pdir_fid = resolve_path(dest_path)
    fname = os.path.basename(local_path)
    size = os.path.getsize(local_path)
    mime = mimetypes.guess_type(fname)[0] or "application/octet-stream"

    m, s = hashlib.md5(), hashlib.sha1()
    with open(local_path, "rb") as f:
        for chunk in iter(lambda: f.read(4 << 20), b""):
            m.update(chunk)
            s.update(chunk)
    md5_hex, sha1_hex = m.hexdigest(), s.hexdigest()

    ts = int(time.time() * 1000)
    pre = api("/file/upload/pre", {
        "ccp_hash_update": True, "dir_name": "", "file_name": fname,
        "format_type": mime, "l_created_at": ts, "l_updated_at": ts,
        "pdir_fid": pdir_fid, "size": size, "parallel_upload": False,
        "md5": md5_hex, "sha1": sha1_hex, "sha256": "",
    })
    if not pre.get("data"):
        raise RuntimeError("预上传失败: %s" % json.dumps(pre, ensure_ascii=False)[:200])
    d = pre["data"]

    if d.get("finish"):
        api("/file/upload/finish", {"obj_key": d["obj_key"], "task_id": d["task_id"]})
        return "秒传完成: %s" % fname

    h = api("/file/update/hash", {"md5": md5_hex, "sha1": sha1_hex, "task_id": d["task_id"]})
    if (h.get("data") or {}).get("finish"):
        api("/file/upload/finish", {"obj_key": d["obj_key"], "task_id": d["task_id"]})
        return "服务端已存在相同文件，跳过实体上传: %s" % fname

    host = "https://%s.%s" % (d["bucket"], d["upload_url"].split("://")[-1].rstrip("/"))
    obj_url = "%s/%s" % (host, d["obj_key"].lstrip("/"))
    part_size = d.get("part_size") or (8 << 20)
    total = max(1, (size + part_size - 1) // part_size)

    etags = []
    with open(local_path, "rb") as f:
        for i in range(1, total + 1):
            blob = f.read(part_size)
            t = now_gmt()
            meta = ("PUT\n\n%s\n%s\nx-oss-date:%s\nx-oss-user-agent:%s\n/%s/%s"
                    "?partNumber=%d&uploadId=%s") % (
                mime, t, t, UA_OSS, d["bucket"], d["obj_key"], i, d["upload_id"])
            key = get_auth_key(d, meta)
            req = urllib.request.Request(
                obj_url + "?partNumber=%d&uploadId=%s" % (i, d["upload_id"]),
                data=blob, method="PUT", headers={
                    "Authorization": key,
                    "Content-Type": mime,
                    "Referer": "https://pan.quark.cn/",
                    "x-oss-date": t,
                    "x-oss-user-agent": UA_OSS,
                })
            try:
                with _opener.open(req, timeout=600) as r:
                    etags.append((i, (r.headers.get("ETag") or "").strip('"')))
            except urllib.error.HTTPError as e:
                detail = " ".join(e.read().decode(errors="replace").split())[:200]
                raise RuntimeError("分片 %d/%d 失败 HTTP %s: %s" % (i, total, e.code, detail))

    xml = ['<?xml version="1.0" encoding="UTF-8"?><CompleteMultipartUpload>']
    for n, et in etags:
        xml.append("<Part><PartNumber>%d</PartNumber><ETag>%s</ETag></Part>" % (n, et))
    xml.append("</CompleteMultipartUpload>")
    xml = "".join(xml).encode()
    c_md5 = base64.b64encode(hashlib.md5(xml).digest()).decode()
    cb_b64 = base64.b64encode(
        json.dumps(d.get("callback") or {}, ensure_ascii=False, separators=(",", ":")).encode()
    ).decode()
    t = now_gmt()
    meta = ("POST\n%s\napplication/xml\n%s\nx-oss-callback:%s\nx-oss-date:%s"
            "\nx-oss-user-agent:%s\n/%s/%s?uploadId=%s") % (
        c_md5, t, cb_b64, t, UA_OSS, d["bucket"], d["obj_key"], d["upload_id"])
    key = get_auth_key(d, meta)
    req = urllib.request.Request(
        obj_url + "?uploadId=" + d["upload_id"], data=xml, method="POST", headers={
            "Authorization": key,
            "Content-MD5": c_md5,
            "Content-Type": "application/xml",
            "Referer": "https://pan.quark.cn/",
            "x-oss-callback": cb_b64,
            "x-oss-date": t,
            "x-oss-user-agent": UA_OSS,
        })
    try:
        with _opener.open(req, timeout=300) as r:
            if r.status not in (200, 203):
                raise RuntimeError("完成分片失败 HTTP %s" % r.status)
    except urllib.error.HTTPError as e:
        detail = " ".join(e.read().decode(errors="replace").split())[:200]
        raise RuntimeError("完成分片失败 HTTP %s（%s）" % (e.code, detail))

    fin = api("/file/upload/finish", {"obj_key": d["obj_key"], "task_id": d["task_id"]})
    if fin.get("_http_error"):
        raise RuntimeError("收尾失败: %s" % json.dumps(fin, ensure_ascii=False)[:200])
    return "上传成功: %s -> %s (%.2f MB)" % (fname, dest_path, size / 1048576)


def main() -> int:
    global COOKIE
    ap = argparse.ArgumentParser()
    ap.add_argument("--config", required=True, help="夸克 MCP config.json（含 cookie）")
    ap.add_argument("--dest", default="/MC模组汉化器", help="夸克目标目录")
    ap.add_argument("files", nargs="+", help="本地文件路径")
    a = ap.parse_args()

    # Git Bash（MSYS）会把 `/MC模组汉化器` 这种以 / 开头的参数改写成
    # `D:/.../PortableGit/MC模组汉化器`（把第一个字母当盘符）。这里把「某个本机
    # 目录前缀」剥掉，恢复成网盘路径；已经是 /xxx 或没有前缀的保持原样。
    a.dest = _clean_dest(a.dest)

    cfg = json.load(open(a.config, encoding="utf-8"))
    COOKIE = cfg.get("cookie", "")
    if not COOKIE:
        print("ERROR: config.json 里没有 cookie 字段")
        return 2

    for p in a.files:
        try:
            print(do_upload(p, a.dest))
        except Exception as e:
            print("ERROR: %s 上传失败: %s: %s" % (p, type(e).__name__, e))
            return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
