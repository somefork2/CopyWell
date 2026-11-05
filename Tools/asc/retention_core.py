"""Retention messaging for one app (App Store Connect → Monetization → Subscriptions → Retention Messaging):
one message in every store locale, a minimal retention offer per plan, an image, a review submission.
Driven by a per-app config module (BUNDLE_ID, PLATFORM, NAME, TEXTS, OFFERS, DISCOUNT, IMAGE, IMAGE_NAME); see tools/retention.py.
Self-contained App Store Connect client (team key from ~/.appstoreconnect/private_keys)."""
import sys, time
from pathlib import Path

import jwt, requests

KEY_ID = "9MBMF5W593"
ISSUER = "da7fbb3c-1e93-4c2f-8aea-652258b05a31"
KEY = (Path.home() / f".appstoreconnect/private_keys/AuthKey_{KEY_ID}.p8").read_text()
BASE = "https://api.appstoreconnect.apple.com"
OPEN = ("PREPARE_FOR_SUBMISSION", "READY_FOR_REVIEW", "DEVELOPER_REJECTED", "REJECTED")


def token():
    now = int(time.time())
    return jwt.encode({"iss": ISSUER, "iat": now, "exp": now + 1100, "aud": "appstoreconnect-v1"}, KEY, algorithm="ES256", headers={"kid": KEY_ID})


def call(method, path, body=None, params=None, ok=(200, 201, 204)):
    url = path if path.startswith("http") else BASE + path
    for attempt in range(8):
        try:
            r = requests.request(method, url, json=body, params=params, headers={"Authorization": f"Bearer {token()}"}, timeout=120)
        except requests.RequestException:
            time.sleep(3 * (attempt + 1)); continue
        if r.status_code < 500 and r.status_code != 429:
            break
        time.sleep(2 * (attempt + 1))
    if r.status_code not in ok:
        raise RuntimeError(f"{method} {path} -> {r.status_code}: {r.text[:1500]}")
    return r.json() if r.text else {}


def get(path, **params):
    return call("GET", path, params=params or None)


def pages(path, **params):
    url, out = path, []
    while url:
        r = call("GET", url, params=params); out += r["data"]
        url, params = r.get("links", {}).get("next"), {}
    return out


def post(type_, attributes=None, relationships=None):
    data = {"type": type_}
    if attributes: data["attributes"] = attributes
    if relationships: data["relationships"] = {k: {"data": v} for k, v in relationships.items()}
    return call("POST", f"/v1/{type_}", {"data": data})["data"]


def patch(type_, id_, attributes):
    return call("PATCH", f"/v1/{type_}/{id_}", {"data": {"type": type_, "id": id_, "attributes": attributes}})["data"]


class App:
    def __init__(self, cfg):
        self.cfg = cfg
        self.id = get("/v1/apps", **{"filter[bundleId]": cfg.BUNDLE_ID})["data"][0]["id"]

    # --- locales -------------------------------------------------------------------------------------------------
    def locales(self):
        """Store locales of the live listing → text key in cfg.TEXTS (en-GB → en, no → nb, ta-IN → ta …)."""
        info = next(i for i in get(f"/v1/apps/{self.id}/appInfos")["data"] if i["attributes"]["appStoreState"] in ("READY_FOR_SALE", "READY_FOR_DISTRIBUTION"))
        out = {}
        for l in pages(f"/v1/appInfos/{info['id']}/appInfoLocalizations", limit=200):
            loc = l["attributes"]["locale"]
            key = loc if loc in self.cfg.TEXTS else {"no": "nb"}.get(loc, loc.split("-")[0])
            if key not in self.cfg.TEXTS:
                raise SystemExit(f"no text for store locale {loc}")
            out[loc] = key
        return out

    # --- message ---------------------------------------------------------------------------------------------------
    def message(self):
        for m in get(f"/v1/apps/{self.id}/retentionMessages")["data"]:
            if m["attributes"].get("referenceName") == self.cfg.NAME:
                return m
        return post("retentionMessages", {"referenceName": self.cfg.NAME}, {"app": {"type": "apps", "id": self.id}})

    def version_open(self, m):
        return next((v for v in get(f"/v1/retentionMessages/{m['id']}/versions")["data"] if v["attributes"]["state"] in OPEN), None)

    def localize(self, v):
        have = {l["attributes"]["locale"]: l for l in pages(f"/v1/retentionMessageVersions/{v['id']}/localizations", limit=200)}
        for loc, key in self.locales().items():
            header, body = self.cfg.TEXTS[key]
            assert len(header) <= 144 and len(body) <= 144, (key, len(header), len(body))
            if loc in have:
                patch("retentionMessageLocalizations", have[loc]["id"], {"header": header, "body": body})
            else:
                post("retentionMessageLocalizations", {"locale": loc, "header": header, "body": body},
                     {"retentionMessageVersion": {"type": "retentionMessageVersions", "id": v["id"]}})
            print("text", loc, flush=True)

    def create(self):
        m = self.message()
        v = self.version_open(m) or post("retentionMessageVersions", None, {"retentionMessage": {"type": "retentionMessages", "id": m["id"]}})
        self.localize(v)
        print("message", m["id"], "version", v["id"], v["attributes"]["state"])

    # --- offers -----------------------------------------------------------------------------------------------------
    def subs(self):
        out = {}
        for g in get(f"/v1/apps/{self.id}/subscriptionGroups")["data"]:
            for s in get(f"/v1/subscriptionGroups/{g['id']}/subscriptions")["data"]:
                out[s["attributes"]["productId"]] = s
        return out

    @staticmethod
    def regular_prices(sid):
        """Current regular price per territory: the latest scheduled price that has already started."""
        out, today = {}, time.strftime("%Y-%m-%d")
        url, params = f"/v1/subscriptions/{sid}/prices", {"include": "subscriptionPricePoint,territory", "limit": 200}
        while url:
            r = call("GET", url, params=params)
            pts = {i["id"]: float(i["attributes"]["customerPrice"]) for i in r.get("included", []) if i["type"] == "subscriptionPricePoints"}
            for p in r["data"]:
                start = p["attributes"].get("startDate") or ""
                if start <= today:
                    t = p["relationships"]["territory"]["data"]["id"]
                    if start >= out.get(t, ("", 0))[0]:
                        out[t] = (start, pts[p["relationships"]["subscriptionPricePoint"]["data"]["id"]])
            url, params = r.get("links", {}).get("next"), {}
        return {t: price for t, (_, price) in out.items()}

    @staticmethod
    def price_points(sid):
        """Every price point of the subscription, grouped by territory: {territory: [(price, id), …]}."""
        out = {}
        for p in pages(f"/v1/subscriptions/{sid}/pricePoints", limit=8000, include="territory"):
            out.setdefault(p["relationships"]["territory"]["data"]["id"], []).append((float(p["attributes"]["customerPrice"]), p["id"]))
        return out

    def offer_points(self, sid):
        """Per territory, the highest price point at or below DISCOUNT × the regular price (or the next point below it):
        the same small discount everywhere, never above the regular price (Apple's equalisation of one USA point
        lands on the regular price in a third of the territories and above it wherever regional prices are lower)."""
        regular, points = self.regular_prices(sid), self.price_points(sid)
        out = []
        for t, r in regular.items():
            below = [p for p in points.get(t, []) if p[0] <= r * self.cfg.DISCOUNT + 1e-9] or [p for p in points.get(t, []) if p[0] < r]
            if below:
                out.append((t, max(below)[1]))
        return out

    def create_offer(self, sub, name, offer_id, duration, mode, periods):
        points = self.offer_points(sub["id"])
        body = {"data": {"type": "retentionOffers",
                         "attributes": {"referenceName": name, "offerId": offer_id, "duration": duration, "offerMode": mode,
                                        "periodCount": periods, "customerEligibilityPaidSubscriptionDurationInMonths": 1},
                         "relationships": {"subscription": {"data": {"type": "subscriptions", "id": sub["id"]}},
                                           "prices": {"data": [{"type": "retentionOfferPrices", "id": f"${{{t}}}"} for t, _ in points]}}},
                "included": [{"type": "retentionOfferPrices", "id": f"${{{t}}}",
                              "relationships": {"subscriptionPricePoint": {"data": {"type": "subscriptionPricePoints", "id": pid}},
                                                "territory": {"data": {"type": "territories", "id": t}}}} for t, pid in points]}
        o = call("POST", "/v1/retentionOffers", body)["data"]
        print("offer created", offer_id, len(points), "territories")
        return o

    def offers(self, replace=False):
        """Creates the retention offers (idempotent by offerId) and links every plan to the message with its offer.
        replace=True first deletes the plan's offers that are not in the config (an offerId can never be reused,
        so a repriced offer gets a new id)."""
        m, subs = self.message(), self.subs()
        wanted = {offer_id for _, _, offer_id, *_ in self.cfg.OFFERS}
        for product, name, offer_id, duration, mode, periods in self.cfg.OFFERS:
            sub = subs[product]
            have = {o["attributes"]["offerId"]: o for o in get(f"/v1/subscriptions/{sub['id']}/retentionOffers")["data"]}
            if replace:
                for old_id, old in list(have.items()):
                    if old_id not in wanted:
                        call("DELETE", f"/v1/subscriptions/{sub['id']}/relationships/retentionMessageOffers", {"data": [{"type": "retentionOffers", "id": old["id"]}]})
                        call("DELETE", f"/v1/retentionOffers/{old['id']}")
                        print("offer deleted", old_id)
            if offer_id in have:
                o = have[offer_id]; print("offer exists", offer_id)
            else:
                o = self.create_offer(sub, name, offer_id, duration, mode, periods)
            call("PATCH", f"/v1/subscriptions/{sub['id']}/relationships/retentionMessage", {"data": {"type": "retentionMessages", "id": m["id"]}})
            call("POST", f"/v1/subscriptions/{sub['id']}/relationships/retentionMessageOffers", {"data": [{"type": "retentionOffers", "id": o["id"]}]})
            print("linked", product, "→ message + offer")

    def reoffer(self):
        self.offers(replace=True)

    def check(self):
        """Offer price against the regular price in every territory."""
        for product, s in self.subs().items():
            regular = self.regular_prices(s["id"])
            for o in get(f"/v1/subscriptions/{s['id']}/retentionOffers")["data"]:
                r = get(f"/v1/retentionOffers/{o['id']}/prices", include="subscriptionPricePoint,territory", limit=200)
                pts = {i["id"]: float(i["attributes"]["customerPrice"]) for i in r.get("included", []) if i["type"] == "subscriptionPricePoints"}
                ratios, same, higher = [], 0, 0
                for p in r["data"]:
                    t, price = p["relationships"]["territory"]["data"]["id"], pts[p["relationships"]["subscriptionPricePoint"]["data"]["id"]]
                    if t not in regular: continue
                    if price == regular[t]: same += 1
                    elif price > regular[t]: higher += 1
                    else: ratios.append(price / regular[t])
                print(product, o["attributes"]["offerId"], len(r["data"]), "territories; same as regular", same, "higher", higher,
                      "discounted", len(ratios), "avg %.2f min %.2f max %.2f" % (sum(ratios) / len(ratios), min(ratios), max(ratios)) if ratios else "")

    # --- image --------------------------------------------------------------------------------------------------------
    def image(self):
        """Uploads cfg.IMAGE (3840×2160) to the Asset Library and places it on the open version (or a new version)."""
        m, path = self.message(), Path(self.cfg.IMAGE)
        png = path.read_bytes()
        img = post("appAssetLibraryImages", {"category": "CREATIVE_ASSETS", "fileName": path.name, "fileSize": len(png), "referenceName": self.cfg.IMAGE_NAME},
                   {"assetLibrary": {"type": "appAssetLibraries", "id": self.id}})
        for op in img["attributes"]["uploadOperations"]:
            requests.request(op["method"], op["url"], data=png[op["offset"]:op["offset"] + op["length"]],
                             headers={h["name"]: h["value"] for h in op["requestHeaders"]}, timeout=300).raise_for_status()
        patch("appAssetLibraryImages", img["id"], {"uploaded": True})
        print("image uploaded", img["id"])
        v, rel = self.version_open(m), {"image": {"type": "appAssetLibraryImages", "id": img["id"]}}
        if v:
            try:
                pl = post("appAssetLibraryPlacements", {"placementType": "RETENTION_MESSAGE_ASSET"}, dict(rel, retentionMessageVersion={"type": "retentionMessageVersions", "id": v["id"]}))
                print("placed on version", v["id"], pl["attributes"].get("state")); return
            except RuntimeError as e:
                print("placement on the open version refused:", str(e)[:200].replace("\n", " "))
        pl = post("appAssetLibraryPlacements", {"placementType": "RETENTION_MESSAGE_ASSET"}, rel)
        v = post("retentionMessageVersions", None, {"retentionMessage": {"type": "retentionMessages", "id": m["id"]}, "placement": {"type": "appAssetLibraryPlacements", "id": pl["id"]}})
        self.localize(v)
        print("new version", v["id"], "with placement", pl["id"])

    # --- grace period, submission, status ------------------------------------------------------------------------------
    def grace(self):
        g = patch("subscriptionGracePeriods", self.id, {"optIn": True, "sandboxOptIn": True, "duration": "SIXTEEN_DAYS", "renewalType": "ALL_RENEWALS"})
        print("grace period", g["attributes"])

    def submit(self):
        m = self.message()
        v = self.version_open(m)
        open_ = [x for x in get("/v1/reviewSubmissions", **{"filter[app]": self.id, "filter[platform]": self.cfg.PLATFORM})["data"]
                 if x["attributes"]["state"] in ("READY_FOR_REVIEW", "WAITING_FOR_REVIEW")]
        rs = open_[0] if open_ else post("reviewSubmissions", {"platform": self.cfg.PLATFORM}, {"app": {"type": "apps", "id": self.id}})
        post("reviewSubmissionItems", None, {"reviewSubmission": {"type": "reviewSubmissions", "id": rs["id"]},
                                              "retentionMessageVersion": {"type": "retentionMessageVersions", "id": v["id"]}})
        print("added to submission", rs["id"], rs["attributes"]["state"])
        if rs["attributes"]["state"] == "READY_FOR_REVIEW":
            patch("reviewSubmissions", rs["id"], {"submitted": True}); print("SUBMITTED", rs["id"])

    def status(self):
        print("grace", get(f"/v1/apps/{self.id}/subscriptionGracePeriod")["data"]["attributes"])
        for m in get(f"/v1/apps/{self.id}/retentionMessages")["data"]:
            print(m["id"], m["attributes"])
            for v in get(f"/v1/retentionMessages/{m['id']}/versions")["data"]:
                print("  version", v["id"], v["attributes"]["state"], len(pages(f"/v1/retentionMessageVersions/{v['id']}/localizations", limit=200)), "localizations")
            print("  subscriptions:", [s["attributes"]["productId"] for s in get(f"/v1/retentionMessages/{m['id']}/subscriptions")["data"]])
        for pid, s in self.subs().items():
            print("  offers", pid, [(o["attributes"]["offerId"], o["attributes"]["duration"], o["attributes"]["periodCount"]) for o in get(f"/v1/subscriptions/{s['id']}/retentionOffers")["data"]])
        for r in get("/v1/reviewSubmissions", **{"filter[app]": self.id})["data"][:3]:
            print("  submission", r["id"], r["attributes"]["platform"], r["attributes"]["state"])


def main(cfg):
    app = App(cfg)
    for cmd in sys.argv[1:] or ["status"]:
        getattr(app, cmd)()
