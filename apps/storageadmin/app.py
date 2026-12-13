"""storageadmin: FriendNet host-offer signup + admin review + Pangolin provisioning.

Runs as a container on the hub itself (joins the pangolin_frontend docker
network) so it can call Pangolin's internal API directly at
http://pangolin:3001. Public signup form has NO auth (it's just a form - low
risk). The /admin review/provisioning UI is gated by a pre-shared bearer
token (ADMIN_TOKEN) since there's only one admin and standing up real auth
for a single-operator tool isn't worth it yet - see README note in this repo
for the tradeoff.

DB is a single SQLite file, bind-mounted so it survives container restarts
and is picked up by the existing nightly backup role (see infra/ansible/roles/backup).
"""
import json
import logging
import os
import secrets
import sqlite3
import urllib.request
from contextlib import closing
from datetime import datetime, timezone

from flask import Flask, abort, g, redirect, render_template, request, session, url_for

DB_PATH = os.environ.get("STORAGEADMIN_DB", "/data/storageadmin.sqlite")
ADMIN_TOKEN = os.environ.get("STORAGEADMIN_ADMIN_TOKEN", "")
PANGOLIN_API_KEY = os.environ.get("PANGOLIN_API_KEY", "")
PANGOLIN_ORG_ID = os.environ.get("PANGOLIN_ORG_ID", "tav-net")
PANGOLIN_BASE = os.environ.get("PANGOLIN_BASE", "http://pangolin:3003/v1")
NTFY_URL = os.environ.get("NTFY_URL", "")  # e.g. http://100.83.99.80:8080/tav-secguard or a dedicated topic
PUBLIC_URL = os.environ.get("STORAGEADMIN_PUBLIC_URL", "https://hub.tavaresm.com/storageadmin")
RELAY_MAIL_URL = os.environ.get("RELAY_MAIL_URL", "https://tav-control.taild4e3f5.ts.net/newuser/relay-mail")
RELAY_TOKEN = os.environ.get("RELAY_TOKEN", "")

log = logging.getLogger("storageadmin")
logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")

app = Flask(__name__)
app.secret_key = os.environ.get("STORAGEADMIN_SESSION_SECRET") or secrets.token_hex(32)
app.config.update(SESSION_COOKIE_SECURE=True, SESSION_COOKIE_HTTPONLY=True,
                   SESSION_COOKIE_SAMESITE="Strict", SESSION_COOKIE_PATH="/storageadmin")

STORAGE_TYPES = [
    ("truenas", "TrueNAS (Core or SCALE)"),
    ("synology", "Synology (DSM)"),
    ("qnap", "QNAP (QTS/QuTS)"),
    ("linux", "Generic Linux server (Docker available)"),
    ("windows", "Windows PC/server"),
    ("other", "Something else"),
]

SCHEMA = """
CREATE TABLE IF NOT EXISTS offers (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL,
    name TEXT NOT NULL,
    email TEXT NOT NULL,
    storage_type TEXT NOT NULL,
    capacity_gb INTEGER NOT NULL,
    max_per_requester_gb INTEGER NOT NULL,
    notes TEXT,
    status TEXT NOT NULL DEFAULT 'new',          -- new | approved | connected | declined
    admin_notes TEXT,
    pangolin_site_id TEXT,
    pangolin_newt_id TEXT,
    pangolin_newt_secret TEXT,                    -- shown once on the connect page, then not redisplayed in lists
    connected_at TEXT,
    email_sent_at TEXT
);
"""


def get_db():
    if "db" not in g:
        g.db = sqlite3.connect(DB_PATH)
        g.db.row_factory = sqlite3.Row
        g.db.execute("PRAGMA foreign_keys = ON")
    return g.db


@app.teardown_appcontext
def close_db(exc):
    db = g.pop("db", None)
    if db is not None:
        db.close()


def init_db():
    os.makedirs(os.path.dirname(DB_PATH), exist_ok=True)
    with closing(sqlite3.connect(DB_PATH)) as db:
        db.executescript(SCHEMA)
        cols = {row[1] for row in db.execute("PRAGMA table_info(offers)")}
        if "email_sent_at" not in cols:
            db.execute("ALTER TABLE offers ADD COLUMN email_sent_at TEXT")
        db.commit()


def now():
    return datetime.now(timezone.utc).isoformat()


def notify(title, message):
    if not NTFY_URL:
        return
    try:
        req = urllib.request.Request(NTFY_URL, data=message.encode(), method="POST",
                                      headers={"Title": title, "Tags": "file_cabinet"})
        urllib.request.urlopen(req, timeout=5)
    except Exception as e:  # a notification must never break the request
        log.warning("ntfy failed: %s", e)


def require_admin():
    token = request.headers.get("X-Admin-Token") or request.args.get("token") or session.get("admin_token")
    if not ADMIN_TOKEN or token != ADMIN_TOKEN:
        abort(403)
    session["admin_token"] = token  # so the browser doesn't need ?token= on every link


def csrf_token():
    if "csrf" not in session:
        session["csrf"] = secrets.token_urlsafe(32)
    return session["csrf"]


def check_csrf():
    if not request.form.get("csrf") or request.form.get("csrf") != session.get("csrf"):
        abort(400, "Form expired. Reload the page and try again.")


app.jinja_env.globals.update(csrf_token=csrf_token)


# ---------------------------------------------------------------- Pangolin API

class PangolinError(Exception):
    pass


def pangolin_request(method, path, body=None):
    if not PANGOLIN_API_KEY:
        raise PangolinError("PANGOLIN_API_KEY is not configured on this deployment yet.")
    url = f"{PANGOLIN_BASE}{path}"
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method,
                                  headers={"Authorization": f"Bearer {PANGOLIN_API_KEY}",
                                           "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=15) as resp:
            return json.loads(resp.read())
    except urllib.error.HTTPError as e:
        detail = e.read().decode(errors="replace")
        raise PangolinError(f"Pangolin API {method} {path} -> HTTP {e.code}: {detail}")
    except Exception as e:
        raise PangolinError(f"Pangolin API {method} {path} unreachable: {e}")


def pangolin_create_site(site_name):
    """Create a newt-type Site for this offer. Returns (siteId, newtId, secret)."""
    resp = pangolin_request("PUT", f"/org/{PANGOLIN_ORG_ID}/site", {"name": site_name, "type": "newt"})
    data = resp.get("data") or {}
    return data.get("siteId") or data.get("niceId"), data.get("newtId"), data.get("secret")


def pangolin_get_site_status(site_id):
    """Best-effort online/offline lookup; returns None if the call fails."""
    try:
        resp = pangolin_request("GET", f"/org/{PANGOLIN_ORG_ID}/site/{site_id}")
        return (resp.get("data") or {}).get("online")
    except PangolinError as e:
        log.warning("site status check failed for %s: %s", site_id, e)
        return None


# ---------------------------------------------------------------- mail relay

class RelayMailError(Exception):
    pass


def send_connect_email(offer, snippet):
    """Email the offerer their connect instructions directly, through the
    relay on tav-control (see tav-web-control's /newuser/relay-mail -
    friendnet-hub has no other way to send real mail, by design: see the
    hub's zero-home-LAN-reach threat model in Friendnet IDEAS.md 3.4)."""
    if not RELAY_TOKEN:
        raise RelayMailError("RELAY_TOKEN is not configured on this deployment yet.")
    snippet_html = snippet.replace("\n", "<br>\n")
    html = (
        f"<div style='font-family:-apple-system,Segoe UI,Roboto,sans-serif;font-size:15px;"
        f"line-height:1.55;color:#1f2328;max-width:640px'>"
        f"<p>Hi {offer['name']},</p>"
        f"<p>Thanks for offering to host storage on FriendNet! Here's how to connect your "
        f"{dict(STORAGE_TYPES).get(offer['storage_type'], offer['storage_type'])}:</p>"
        f"<div style='background:#f6f8fa;border:1px solid #d0d7de;border-radius:8px;"
        f"padding:14px 16px;margin:14px 0'>{snippet_html}</div>"
        f"<p>Questions? Just reply to this email.</p>"
        f"</div>"
    )
    text = f"Hi {offer['name']},\n\nThanks for offering to host storage on FriendNet! Instructions:\n\n{snippet}\n"
    body = json.dumps({"to": offer["email"], "subject": "Connect your FriendNet storage",
                        "html": html, "text": text}).encode()
    req = urllib.request.Request(RELAY_MAIL_URL, data=body, method="POST",
                                  headers={"X-Relay-Token": RELAY_TOKEN, "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=15) as resp:
            result = json.loads(resp.read())
    except urllib.error.HTTPError as e:
        raise RelayMailError(f"relay-mail HTTP {e.code}: {e.read().decode(errors='replace')}")
    except Exception as e:
        raise RelayMailError(f"relay-mail unreachable: {e}")
    if not result.get("ok"):
        raise RelayMailError(f"relay-mail rejected: {result}")


# ---------------------------------------------------------------- install snippets

def install_snippet(storage_type, newt_id, secret):
    endpoint = "https://hub.tavaresm.com"
    generic_docker = f"""docker run -d --name newt --restart unless-stopped \\
  -e PANGOLIN_ENDPOINT="{endpoint}" \\
  -e NEWT_ID="{newt_id}" \\
  -e NEWT_SECRET="{secret}" \\
  fosrl/newt"""
    if storage_type == "truenas":
        return (
            "**TrueNAS (SCALE, Apps tab):**\n"
            "1. Apps -> Discover Apps -> search \"Custom App\" (or use the official Newt chart if listed).\n"
            "2. Image: `fosrl/newt:latest`.\n"
            "3. Environment variables (type these exactly, including https://):\n"
            f"   - `PANGOLIN_ENDPOINT` = `{endpoint}`  <- must include https://, "
            "not just the domain name, or the connection will fail with "
            "\"unsupported protocol scheme\"\n"
            f"   - `NEWT_ID` = `{newt_id}`\n"
            f"   - `NEWT_SECRET` = `{secret}`\n"
            "4. No ports need to be published - Newt only makes outbound connections.\n"
            "5. Deploy. Within a minute it should show connected on our side.\n\n"
            "(TrueNAS Core / jails: use the Linux generic steps inside a jail with Docker, "
            "or ask for a bhyve VM route - let us know.)"
        )
    if storage_type in ("synology", "qnap"):
        vendor = "Synology (Container Manager)" if storage_type == "synology" else "QNAP (Container Station)"
        return (
            f"**{vendor}:**\n"
            "1. Open the Docker/Container app, search image `fosrl/newt`, pull latest.\n"
            "2. Create a container with these environment variables "
            "(type these exactly, including https://):\n"
            f"   - `PANGOLIN_ENDPOINT` = `{endpoint}`  <- must include https://, "
            "not just the domain name, or the connection will fail with "
            "\"unsupported protocol scheme\"\n"
            f"   - `NEWT_ID` = `{newt_id}`\n"
            f"   - `NEWT_SECRET` = `{secret}`\n"
            "3. No port mappings needed (outbound only). Start the container.\n\n"
            "Equivalent one-liner if you have SSH/shell access instead:\n\n"
            f"```\n{generic_docker}\n```"
        )
    if storage_type == "windows":
        return (
            "**Windows:**\n"
            "1. Download the Newt binary for Windows from https://github.com/fosrl/newt/releases\n"
            "2. Run from an elevated PowerShell:\n\n"
            f"```powershell\n.\\newt.exe --id {newt_id} --secret {secret} --endpoint {endpoint}\n```\n\n"
            "3. For it to survive reboots, set it up as a scheduled task or Windows service "
            "(ask us and we'll walk you through it)."
        )
    # linux / other default
    return (
        "**Linux (Docker):**\n\n"
        f"```\n{generic_docker}\n```\n\n"
        "No ports need to be opened or forwarded - Newt only makes outbound connections to us."
    )


# ---------------------------------------------------------------- routes

@app.route("/storageadmin/", methods=["GET", "POST"])
@app.route("/storageadmin", methods=["GET", "POST"])
def signup():
    form = {"name": "", "email": "", "storage_type": "truenas", "capacity_gb": 500,
            "max_per_requester_gb": 250, "notes": ""}
    errors = []
    submitted = None
    if request.method == "POST":
        check_csrf()
        form.update(
            name=request.form.get("name", "").strip()[:100],
            email=request.form.get("email", "").strip().lower()[:200],
            storage_type=request.form.get("storage_type", "other"),
            notes=request.form.get("notes", "").strip()[:2000],
        )
        try:
            form["capacity_gb"] = int(request.form.get("capacity_gb", "0"))
        except ValueError:
            form["capacity_gb"] = 0
        try:
            form["max_per_requester_gb"] = int(request.form.get("max_per_requester_gb", "0"))
        except ValueError:
            form["max_per_requester_gb"] = 0

        if not form["name"]:
            errors.append("Name is required.")
        if "@" not in form["email"]:
            errors.append("A valid email is required.")
        if form["storage_type"] not in {t for t, _ in STORAGE_TYPES}:
            errors.append("Pick a storage type.")
        if form["capacity_gb"] <= 0:
            errors.append("Total capacity must be a positive number of GB.")
        if form["max_per_requester_gb"] <= 0 or form["max_per_requester_gb"] > form["capacity_gb"]:
            errors.append("Max per requester must be positive and no more than your total capacity.")

        if not errors:
            db = get_db()
            cur = db.execute(
                "INSERT INTO offers (created_at, updated_at, name, email, storage_type, capacity_gb, "
                "max_per_requester_gb, notes, status) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'new')",
                (now(), now(), form["name"], form["email"], form["storage_type"], form["capacity_gb"],
                 form["max_per_requester_gb"], form["notes"]),
            )
            db.commit()
            submitted = cur.lastrowid
            label = dict(STORAGE_TYPES).get(form["storage_type"], form["storage_type"])
            notify("New FriendNet storage offer",
                   f"{form['name']} ({form['email']}) offered {form['capacity_gb']}GB on {label}, "
                   f"max {form['max_per_requester_gb']}GB/requester. Review: {PUBLIC_URL}/admin")
    return render_template("signup.html", form=form, errors=errors, submitted=submitted,
                            storage_types=STORAGE_TYPES)


@app.route("/storageadmin/admin")
def admin_list():
    require_admin()
    db = get_db()
    rows = db.execute("SELECT * FROM offers ORDER BY created_at DESC").fetchall()
    return render_template("admin.html", offers=rows, storage_types=dict(STORAGE_TYPES))


@app.route("/storageadmin/admin/<int:offer_id>/approve", methods=["POST"])
def admin_approve(offer_id):
    require_admin()
    check_csrf()
    db = get_db()
    offer = db.execute("SELECT * FROM offers WHERE id = ?", (offer_id,)).fetchone()
    if not offer:
        abort(404)
    if offer["pangolin_site_id"]:
        return redirect(url_for("admin_connect", offer_id=offer_id))

    site_name = f"friend-{offer['name'].lower().replace(' ', '-')}-{offer_id}"
    try:
        site_id, newt_id, secret = pangolin_create_site(site_name)
    except PangolinError as e:
        log.exception("pangolin create site failed")
        db.execute("UPDATE offers SET admin_notes = ?, updated_at = ? WHERE id = ?",
                   (f"Provisioning failed: {e}", now(), offer_id))
        db.commit()
        return redirect(url_for("admin_list"))

    db.execute(
        "UPDATE offers SET status='approved', pangolin_site_id=?, pangolin_newt_id=?, "
        "pangolin_newt_secret=?, updated_at=? WHERE id=?",
        (site_id, newt_id, secret, now(), offer_id),
    )
    db.commit()
    notify("FriendNet host provisioned", f"Pangolin site '{site_name}' created for offer #{offer_id}.")

    snippet = install_snippet(offer["storage_type"], newt_id, secret)
    try:
        send_connect_email(dict(offer), snippet)
        db.execute("UPDATE offers SET email_sent_at=? WHERE id=?", (now(), offer_id))
        db.commit()
        notify("FriendNet connect email sent", f"Sent connect instructions to {offer['email']} for offer #{offer_id}.")
    except RelayMailError as e:
        log.exception("send_connect_email failed")
        db.execute("UPDATE offers SET admin_notes=?, updated_at=? WHERE id=?",
                   (f"Site provisioned but the email failed to send: {e}", now(), offer_id))
        db.commit()
        notify("FriendNet connect email FAILED",
               f"Offer #{offer_id} ({offer['email']}) provisioned but email send failed: {e}")

    return redirect(url_for("admin_connect", offer_id=offer_id))


@app.route("/storageadmin/admin/<int:offer_id>/connect")
def admin_connect(offer_id):
    require_admin()
    db = get_db()
    offer = db.execute("SELECT * FROM offers WHERE id = ?", (offer_id,)).fetchone()
    if not offer or not offer["pangolin_newt_id"]:
        abort(404)
    snippet = install_snippet(offer["storage_type"], offer["pangolin_newt_id"], offer["pangolin_newt_secret"])
    online = pangolin_get_site_status(offer["pangolin_site_id"]) if offer["pangolin_site_id"] else None
    return render_template("connect.html", offer=offer, snippet=snippet, online=online)


@app.route("/storageadmin/admin/<int:offer_id>/mark_connected", methods=["POST"])
def admin_mark_connected(offer_id):
    require_admin()
    check_csrf()
    db = get_db()
    db.execute("UPDATE offers SET status='connected', connected_at=?, updated_at=? WHERE id=?",
               (now(), now(), offer_id))
    db.commit()
    return redirect(url_for("admin_list"))


@app.route("/storageadmin/admin/<int:offer_id>/resend_email", methods=["POST"])
def admin_resend_email(offer_id):
    require_admin()
    check_csrf()
    db = get_db()
    offer = db.execute("SELECT * FROM offers WHERE id = ?", (offer_id,)).fetchone()
    if not offer or not offer["pangolin_newt_id"]:
        abort(404)
    snippet = install_snippet(offer["storage_type"], offer["pangolin_newt_id"], offer["pangolin_newt_secret"])
    try:
        send_connect_email(dict(offer), snippet)
        db.execute("UPDATE offers SET email_sent_at=?, admin_notes=NULL, updated_at=? WHERE id=?",
                   (now(), now(), offer_id))
        db.commit()
    except RelayMailError as e:
        db.execute("UPDATE offers SET admin_notes=?, updated_at=? WHERE id=?",
                   (f"Resend failed: {e}", now(), offer_id))
        db.commit()
    return redirect(url_for("admin_connect", offer_id=offer_id))


@app.route("/storageadmin/admin/<int:offer_id>/decline", methods=["POST"])
def admin_decline(offer_id):
    require_admin()
    check_csrf()
    db = get_db()
    db.execute("UPDATE offers SET status='declined', updated_at=? WHERE id=?", (now(), offer_id))
    db.commit()
    return redirect(url_for("admin_list"))


@app.route("/storageadmin/healthz")
def healthz():
    try:
        get_db().execute("SELECT 1")
        return {"ok": True}
    except Exception as e:
        return {"ok": False, "error": type(e).__name__}, 503


init_db()

if __name__ == "__main__":
    app.run("0.0.0.0", 8080)
