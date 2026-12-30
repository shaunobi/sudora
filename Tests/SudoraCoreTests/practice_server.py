import base64, email, email.policy, http.server, json, re, socketserver, sys, threading, time, urllib.parse

USER, PASSWORD = "robin@studio.example", 'pa"ss\\word'
MOVE = "--no-move" not in sys.argv
lock = threading.RLock()
changed = threading.Condition(lock)


class Folder:
    def __init__(self, flags=()):
        self.flags, self.messages, self.next, self.validity = flags, [], 1, 700

    def add(self, raw, flags=(), date=None):
        self.messages.append({"uid": self.next, "raw": raw, "flags": set(flags),
                              "date": date or time.strftime("%d-%b-%Y %H:%M:%S +0000", time.gmtime())})
        self.next += 1


folders = {"INBOX": Folder(), "INBOX.Sent": Folder(("\\Sent",)), "INBOX.Trash": Folder(("\\Trash",)),
           "INBOX.Entw&APw-rfe": Folder(("\\Drafts",))}
log = []
events = {}
history = []
sent = []
passes = [0]


def quote(value):
    if value is None:
        return b"NIL"
    data = value if isinstance(value, bytes) else str(value).encode()
    if any(b in data for b in b'"\\\r\n') or any(b > 126 for b in data):
        return b"{%d}\r\n" % len(data) + data
    return b'"' + data + b'"'


def params(pairs):
    return b"NIL" if not pairs else b"(" + b" ".join(quote(k) + b" " + quote(v) for k, v in pairs) + b")"


def raw_params(part, header):
    items = part.get_params(header=header) or []
    result = []
    for key, value in items[1:]:
        if isinstance(value, tuple):
            key, value = key + "*", "%s'%s'%s" % (value[0] or "", value[1] or "", urllib.parse.quote(value[2], encoding="latin-1"))
        result.append((key, value))
    return result


def body(part):
    return part.as_bytes(policy=email.policy.compat32.clone(linesep="\r\n")).split(b"\r\n\r\n", 1)[1]


def structure(part):
    if part.get_content_maintype() == "multipart":
        inner = b"".join(structure(p) for p in part.get_payload())
        return b"(" + inner + b" " + quote(part.get_content_subtype()) + b" " + params(raw_params(part, "content-type")) + b" NIL NIL NIL)"
    data = body(part)
    disposition = part.get("content-disposition")
    fields = [quote(part.get_content_maintype()), quote(part.get_content_subtype()), params(raw_params(part, "content-type")),
              quote(part.get("content-id")), b"NIL", quote(part.get("content-transfer-encoding", "7bit")), b"%d" % len(data)]
    if part.get_content_maintype() == "text":
        fields.append(b"%d" % data.count(b"\n"))
    fields += [b"NIL", b"(" + quote(disposition.split(";")[0]) + b" " + params(raw_params(part, "content-disposition")) + b")"
               if disposition else b"NIL", b"NIL", b"NIL"]
    return b"(" + b" ".join(fields) + b")"


def section(message, path):
    part = message
    for number in path.split("."):
        if part.get_content_maintype() == "multipart":
            part = part.get_payload()[int(number) - 1]
    return body(part)


class IMAP(socketserver.StreamRequestHandler):
    def out(self, data):
        self.wfile.write((data if isinstance(data, bytes) else data.encode()) + b"\r\n")

    def uids(self, text, folder):
        known = [m["uid"] for m in folder.messages]
        result = set()
        for piece in text.split(","):
            low, _, high = piece.partition(":")
            top = max(known or [0])
            low = top if low == "*" else int(low)
            high = low if not high else top if high == "*" else int(high)
            result |= {u for u in known if min(low, high) <= u <= max(low, high)}
        return [m for m in folder.messages if m["uid"] in result]

    def expunge(self, folder, doomed):
        for m in doomed:
            self.out("* %d EXPUNGE" % (folder.messages.index(m) + 1))
            folder.messages.remove(m)

    def handle(self):
        self.out("* OK Practice server ready.")
        signed, current, writable, count = False, None, False, 0
        capabilities = "IMAP4rev1 AUTH=PLAIN SPECIAL-USE UIDPLUS CONDSTORE IDLE" + (" MOVE" if MOVE else "")
        while True:
            line = self.rfile.readline()
            if not line:
                return
            tag, _, rest = line.decode().rstrip("\r\n").partition(" ")
            command = rest.split(" ")[0].upper()
            uid = command == "UID"
            if uid:
                rest = rest[4:]
                command = rest.split(" ")[0].upper()
            args = rest[len(command):].strip()
            with lock:
                if command not in ("AUTHENTICATE", "NOOP", "CAPABILITY"):
                    log.append(rest)
                if command == "CAPABILITY":
                    self.out("* CAPABILITY " + capabilities)
                elif command == "AUTHENTICATE":
                    self.out("+ ")
                    reply = base64.b64decode(self.rfile.readline())
                    signed = reply == ("\0%s\0%s" % (USER, PASSWORD)).encode()
                    if not signed:
                        self.out(tag + " NO [AUTHENTICATIONFAILED] Authentication failed.")
                        continue
                elif command == "NOOP":
                    pass
                elif not signed:
                    self.out(tag + " BAD Sign in first.")
                    continue
                elif command == "LIST":
                    for name, folder in folders.items():
                        self.out('* LIST (\\HasNoChildren %s) "." %s' % (" ".join(folder.flags), '"%s"' % name))
                    self.out('* LIST (\\Noselect) "." "INBOX.Parent"')
                elif command == "STATUS":
                    name = re.match(r'"([^"]*)"', args).group(1)
                    f = folders[name]
                    stamp = sum(hash(tuple(sorted(m["flags"]))) % 9973 + m["uid"] for m in f.messages)
                    self.out('* STATUS "%s" (UIDVALIDITY %d UIDNEXT %d MESSAGES %d UNSEEN %d HIGHESTMODSEQ %d)' % (
                        name, f.validity, f.next, len(f.messages), sum("\\Seen" not in m["flags"] for m in f.messages), stamp))
                elif command in ("SELECT", "EXAMINE"):
                    current, writable = folders[args.strip('"')], command == "SELECT"
                    count = len(current.messages)
                    self.out("* %d EXISTS" % count)
                    self.out("* OK [UIDVALIDITY %d] UIDs valid" % current.validity)
                elif command == "FETCH" and uid:
                    span, _, items = args.partition(" ")
                    for m in self.uids(span, current):
                        message = email.message_from_bytes(m["raw"])
                        fields = [b"UID %d" % m["uid"]]
                        if "FLAGS" in items:
                            fields.append(b"FLAGS (" + " ".join(sorted(m["flags"])).encode() + b")")
                        if "INTERNALDATE" in items:
                            fields.append(b"INTERNALDATE " + quote(m["date"]))
                        if "BODYSTRUCTURE" in items:
                            fields.append(b"BODYSTRUCTURE " + structure(message))
                        for name, limit in re.findall(r"BODY\.PEEK\[([^\]]*)\](?:<0\.(\d+)>)?", items):
                            data = m["raw"].split(b"\r\n\r\n")[0] + b"\r\n\r\n" if name == "HEADER" else section(message, name)
                            data = data[:int(limit)] if limit else data
                            fields.append(b"BODY[%s]%s {%d}\r\n" % (name.encode(), b"<0>" if limit else b"", len(data)) + data)
                        self.out(b"* %d FETCH (" % (current.messages.index(m) + 1) + b" ".join(fields) + b")")
                elif command in ("STORE", "MOVE", "COPY", "EXPUNGE") and not writable:
                    self.out(tag + " NO [READ-ONLY] Folder is read-only.")
                    continue
                elif command == "STORE":
                    span, action, flags = args.split(" ", 2)
                    for m in self.uids(span, current):
                        names = set(flags.strip("()").split())
                        m["flags"] = m["flags"] | names if action.startswith("+") else m["flags"] - names
                elif command in ("MOVE", "COPY"):
                    span, _, name = args.partition(" ")
                    name = name.strip('"')
                    if name not in folders:
                        self.out(tag + " NO [TRYCREATE] No such folder.")
                        continue
                    chosen = self.uids(span, current)
                    for m in chosen:
                        folders[name].add(m["raw"], m["flags"], m["date"])
                    if command == "MOVE":
                        self.expunge(current, chosen)
                elif command == "EXPUNGE" and uid:
                    self.expunge(current, [m for m in self.uids(args, current) if "\\Deleted" in m["flags"]])
                elif command == "IDLE":
                    self.out("+ idling")
                    done = threading.Event()
                    def wait():
                        self.rfile.readline()
                        with lock:
                            done.set()
                            changed.notify_all()
                    threading.Thread(target=wait, daemon=True).start()
                    while not done.is_set():
                        if len(current.messages) != count:
                            count = len(current.messages)
                            self.out("* %d EXISTS" % count)
                        changed.wait()
                elif command == "CREATE":
                    folders[args.strip('"')] = Folder()
                elif command == "APPEND":
                    name = re.match(r'"([^"]*)"', args).group(1)
                    self.out("+ Go ahead")
                    folders[name].add(self.rfile.read(int(re.search(r"\{(\d+)\}$", args).group(1))), ["\\Seen"])
                    self.rfile.readline()
                else:
                    self.out(tag + " BAD Unknown command.")
                    continue
            self.out(tag + " OK Done.")


class SMTP(socketserver.StreamRequestHandler):
    def handle(self):
        say = lambda text: self.wfile.write((text + "\r\n").encode())
        say("220 practice ESMTP")
        signed, people = False, []
        while True:
            line = self.rfile.readline().decode().rstrip("\r\n")
            verb = line[:4].upper()
            if not line or verb == "QUIT":
                return say("221 Bye")
            if verb == "EHLO":
                say("250-practice")
                say("250-SIZE 30000000")
                say("250 AUTH PLAIN LOGIN")
            elif verb == "AUTH":
                signed = base64.b64decode(line.split(" ")[2]) == ("\0%s\0%s" % (USER, PASSWORD)).encode()
                say("235 OK" if signed else "535 5.7.8 Authentication failed")
            elif not signed:
                say("530 Sign in first")
            elif verb == "MAIL":
                people = []
                say("250 OK")
            elif verb == "RCPT":
                person = re.search(r"<(.*)>", line).group(1)
                if person.startswith("nobody@"):
                    say("550 5.1.1 No such person")
                else:
                    people.append(person)
                    say("250 OK")
            elif verb == "DATA":
                say("354 Go ahead")
                data = b""
                while True:
                    piece = self.rfile.readline()
                    if piece == b".\r\n":
                        break
                    data += piece[1:] if piece.startswith(b".") else piece
                with lock:
                    sent.append({"to": people, "data": data.decode()})
                    if USER in people:
                        folders["INBOX"].add(data)
                say("250 Queued")
            else:
                say("502 Unknown")


class Calendar(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *_):
        pass

    def answer(self, code, text="", kind="application/xml; charset=utf-8", headers={}):
        data = text.encode()
        self.send_response(code)
        for name, value in headers.items():
            self.send_header(name, value)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def allowed(self):
        self.text = self.rfile.read(int(self.headers.get("Content-Length", 0))).decode()
        good = "Basic " + base64.b64encode(("robin:" + PASSWORD).encode()).decode()
        if self.path.startswith("/google/"):
            good = "Bearer pass%d" % passes[0]
            if self.headers.get("If-None-Match"):
                self.answer(400)
                return False
        if self.headers.get("Authorization") == good:
            return True
        self.answer(401)

    def multi(self, items, more=""):
        self.answer(207, '<?xml version="1.0"?><d:multistatus xmlns:d="DAV:" xmlns:cal="urn:ietf:params:xml:ns:caldav">' + "".join(
            "<d:response><d:href>%s</d:href><d:propstat><d:prop>%s</d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>"
            % item for item in items) + more + "</d:multistatus>")

    def do_PROPFIND(self):
        if not self.allowed():
            return
        home = "/remote.php/dav/calendars/robin/"
        calendar = lambda name, kind: (home + name + "/", "<d:displayname>%s</d:displayname><d:resourcetype><d:collection/><cal:calendar/>"
                                       "</d:resourcetype><cal:supported-calendar-component-set><cal:comp name='%s'/>"
                                       "</cal:supported-calendar-component-set><d:sync-token>http://sabre.io/ns/sync/%d</d:sync-token>"
                                       "<d:current-user-principal><d:href>/remote.php/dav/principals/users/robin/</d:href></d:current-user-principal>"
                                       % (name.title(), kind, len(history)))
        if self.path.startswith("/google/dav/"):
            if "--no-list" in sys.argv and self.headers["Depth"] == "1":
                return self.answer(500)
            files = [(path, "<d:getetag>&quot;%d&quot;</d:getetag>" % tag) for path, (tag, _) in events.items() if path.startswith(self.path)]
            whole = (self.path, "<d:sync-token>http://127.0.0.1/sync/%d</d:sync-token>" % len(history))
            return self.multi([whole] + (files if self.headers["Depth"] == "1" else []))
        if self.path == "/remote.php/dav/":
            self.multi([(self.path, "<d:current-user-principal><d:href>/remote.php/dav/principals/users/robin/</d:href></d:current-user-principal>")])
        elif self.path.endswith("/users/robin/"):
            self.multi([(self.path, "<cal:calendar-home-set><d:href>%s</d:href></cal:calendar-home-set>" % home)])
        elif self.path == home:
            self.multi([(home, "<d:resourcetype><d:collection/></d:resourcetype>"), calendar("personal", "VEVENT"), calendar("tasks", "VTODO")]
                       + ([calendar("work", "VEVENT")] if "--work" in sys.argv else [])
                       + ([(path, props + "<o:owner-principal xmlns:o='http://owncloud.org/ns'>principals/users/casey</o:owner-principal>"
                            "<d:current-user-privilege-set><d:privilege><d:read/></d:privilege></d:current-user-privilege-set>")
                           for path, props in [calendar("meetings_shared_by_casey", "VEVENT")]] if "--shared" in sys.argv else []))
        elif self.path.startswith(home):
            self.multi([(path, "<d:getetag>&quot;%d&quot;</d:getetag>" % tag) for path, (tag, _) in events.items() if path.startswith(self.path)])
        else:
            self.answer(404)

    def do_REPORT(self):
        if self.allowed():
            if "--no-dates" in sys.argv and "<c:time-range" in self.text:
                return self.answer(500)
            if "sync-collection" in self.text:
                since = int(re.search(r"sync/(\d+)<", self.text).group(1))
                paths = {path for path in history[since:] if path.startswith(self.path)}
                gone = "".join("<d:response><d:href>%s</d:href><d:status>HTTP/1.1 404 Not Found</d:status></d:response>" % path
                               for path in paths if path not in events)
                return self.multi([(path, "<d:getetag>&quot;%d&quot;</d:getetag>" % events[path][0]) for path in paths if path in events], gone)
            wanted = re.search(r"<c:text-match[^>]*>([^<]*)<", self.text)
            listed = re.findall(r"<d:href>([^<]*)<", self.text)
            escape = lambda t: t.replace("&", "&amp;").replace("<", "&lt;")
            self.multi([(path, "<d:getetag>&quot;%d&quot;</d:getetag><d:getlastmodified>%s</d:getlastmodified><cal:calendar-data>%s</cal:calendar-data>"
                         % (tag, time.strftime("%a, %d %b %Y %H:%M:%S GMT", time.gmtime(1.79e9 + tag * 86400)), escape(text)))
                        for path, (tag, text) in events.items() if path.startswith(self.path)
                        and ("UID:" + wanted.group(1) in text if wanted else path in listed or "<c:time-range" in self.text)])

    def do_PUT(self):
        if self.allowed():
            old = events.get(self.path)
            if old and self.headers.get("If-Match") != '"%d"' % old[0] or not old and self.headers.get("If-None-Match") != "*" and not self.path.startswith("/google/"):
                return self.answer(412)
            events[self.path] = (len(history) + 1, self.text)
            history.append(self.path)
            log.append("PUT " + self.headers.get("Schedule-Reply", ""))
            self.answer(204 if old else 201)

    def do_DELETE(self):
        if self.allowed():
            if self.path not in events:
                return self.answer(404)
            if self.headers.get("If-Match") != '"%d"' % events[self.path][0]:
                return self.answer(412)
            del events[self.path]
            history.append(self.path)
            log.append("DELETE " + self.headers.get("Schedule-Reply", ""))
            self.answer(204)

    def do_MOVE(self):
        if self.allowed():
            if self.path.startswith("/google/"):
                return self.answer(405)
            target = urllib.parse.urlparse(self.headers["Destination"]).path
            if target in events:
                return self.answer(412)
            events[target] = events.pop(self.path)
            history.extend([self.path, target])
            self.answer(201)

    def do_GET(self):
        if self.path.startswith("/google/api/users/me/calendarList"):
            if self.allowed():
                more = "pageToken" in self.path
                item = lambda id, name, role, **more: dict(more, id=id, summary=name, accessRole=role, backgroundColor="#45b5aa")
                self.answer(200, json.dumps({"items": [item("robin@mail.example", "Robin", "owner", primary=True)]
                                             if not more else [item("club@group.calendar.google.com", "Club", "writer"), item("drew@mail.example", "Drew", "freeBusyReader")],
                                             **({} if more else {"nextPageToken": "2"})}), "application/json")
            return
        with lock:
            if self.path != "/":
                log.append("GET " + self.path)
            state = {"log": log, "sent": sent, "events": {k: v[1] for k, v in events.items()},
                     "folders": {n: [{"uid": m["uid"], "flags": sorted(m["flags"]), "raw": m["raw"].decode("utf-8", "replace")}
                                     for m in f.messages] for n, f in folders.items()}}
            self.answer(200, json.dumps(state), "application/json")

    def do_POST(self):
        if self.path == "/google/api/freeBusy":
            if self.allowed():
                asked = json.loads(self.text)
                self.answer(200, json.dumps({"calendars": {item["id"]: {"busy": [{"start": asked["timeMin"], "end": asked["timeMin"][:11] + "23:59:59Z"}]}
                                                           if item["id"].startswith("drew") else {"errors": [{"reason": "notFound"}], "busy": []}
                                                           for item in asked["items"]}}), "application/json")
            return
        text = self.rfile.read(int(self.headers["Content-Length"]))
        if self.path == "/google/token":
            fields = dict(urllib.parse.parse_qsl(text.decode()))
            good = fields.get("refresh_token") == "keep" or fields.get("code") == "code" and fields.get("code_verifier")
            if not good or fields.get("client_id") != "1.apps.example":
                return self.answer(400, '{"error": "invalid_grant"}', "application/json")
            passes[0] += 1
            return self.answer(200, json.dumps({"access_token": "pass%d" % passes[0], "expires_in": 3600, "refresh_token": "keep"}), "application/json")
        if self.path == "/google/expire":
            passes[0] += 1
            return self.answer(200)
        with lock:
            name, flags = self.headers["X-Folder"], self.headers.get("X-Flags", "").split()
            if self.path == "/flags":
                for m in folders[name].messages:
                    if m["uid"] == int(text):
                        m["flags"] = set(flags)
            elif self.path == "/renumber":
                folders[name].validity += 1
            else:
                folders[name].add(re.sub(rb"\r?\n", b"\r\n", text), flags, self.headers.get("X-Date"))
            changed.notify_all()
        self.answer(200)


class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = daemon_threads = True


servers = [Server(("127.0.0.1", 0), handler) for handler in (IMAP, SMTP, Calendar)]
for server in servers:
    threading.Thread(target=server.serve_forever, daemon=True).start()
print(" ".join(str(s.server_address[1]) for s in servers), flush=True)
sys.stdin.read()
