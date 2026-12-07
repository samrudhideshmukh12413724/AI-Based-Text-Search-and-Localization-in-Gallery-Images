import re
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Union, Dict, Any, List, Optional
import cv2
import numpy as np


# UPI Payment Provider VPA Suffix Mapping
UPI_PROVIDER_MAP = {
    "@ybl": "PhonePe",
    "@ibl": "PhonePe",
    "@axl": "PhonePe",
    "@okhdfcbank": "Google Pay",
    "@okaxis": "Google Pay",
    "@oksbi": "Google Pay",
    "@okicici": "Google Pay",
    "@paytm": "Paytm",
    "@ptaxis": "Paytm",
    "@pthdfc": "Paytm",
    "@ptyes": "Paytm",
    "@upi": "BHIM",
    "@apl": "Amazon Pay",
    "@yapl": "Amazon Pay",
    "@axisb": "Cred",
    "@cred": "Cred",
    "@bharatpe": "BharatPe",
    "@postbank": "India Post Payments Bank",
}


_SOCIAL_DOMAIN_MAP = {
    "instagram.com": "Instagram",
    "facebook.com": "Facebook",
    "fb.com": "Facebook",
    "linkedin.com": "LinkedIn",
    "twitter.com": "Twitter X",
    "x.com": "Twitter X",
    "youtube.com": "YouTube",
    "youtu.be": "YouTube",
    "wa.me": "WhatsApp",
    "whatsapp.com": "WhatsApp",
    "github.com": "GitHub",
}

_SOCIAL_GENERIC_SEGMENTS = {
    "in", "p", "reel", "reels", "stories", "explore", "user", "users",
    "channel", "c", "profile", "profile.php", "pages", "groups", "company",
    "pub", "watch", "share", "intent", "status",
}


def _extract_handle_tokens(raw_handle: str) -> List[str]:
    """Extracts readable alphabetic name tokens from a VPA local-part or social handle."""
    tokens = re.findall(r"[a-zA-Z]{3,}", raw_handle)
    return [t for t in tokens if t.lower() not in _SOCIAL_GENERIC_SEGMENTS]


def _identify_provider_from_vpa_or_url(vpa: str, raw_url: str) -> Optional[str]:
    """Identifies payment application or provider from UPI VPA suffix or URL scheme."""
    vpa_lower = vpa.lower().strip()
    url_lower = raw_url.lower().strip()

    # Check URL schemes / domains
    if "phonepe" in url_lower or "phon.pe" in url_lower:
        return "PhonePe"
    if "paytm" in url_lower:
        return "Paytm"
    if "tez://" in url_lower or "gpay://" in url_lower or "google" in url_lower:
        return "Google Pay"
    if "bharatpe" in url_lower:
        return "BharatPe"

    # Check VPA handle
    for handle, provider in UPI_PROVIDER_MAP.items():
        if vpa_lower.endswith(handle):
            return provider

    return None


def parse_emvco_tlv(payload: str) -> Dict[str, str]:
    """
    Parses EMVCo / BharatQR Tag-Length-Value payload (starts with '000201').
    Extracts tags like:
      - Tag 59: Merchant Name
      - Tag 60: Merchant City
      - Tag 26-51: Merchant Account Information (UPI VPAs)
    """
    tags: Dict[str, str] = {}
    i = 0
    payload_len = len(payload)
    while i + 4 <= payload_len:
        tag = payload[i:i+2]
        try:
            length = int(payload[i+2:i+4])
        except ValueError:
            break
        val_start = i + 4
        val_end = val_start + length
        if val_end > payload_len:
            break
        value = payload[val_start:val_end]
        tags[tag] = value
        i = val_end
    return tags


def parse_vcard_or_mecard(payload: str) -> Dict[str, str]:
    """Extracts name, org, and phone from vCard or MeCard format."""
    data = {}
    # MeCard format: MECARD:N:Name;ORG:Company;TEL:1234567890;;
    if payload.upper().startswith("MECARD:"):
        n_match = re.search(r"\bN:([^;]+)", payload, re.IGNORECASE)
        org_match = re.search(r"\bORG:([^;]+)", payload, re.IGNORECASE)
        tel_match = re.search(r"\bTEL:([^;]+)", payload, re.IGNORECASE)
        if n_match:
            data["name"] = n_match.group(1).strip()
        if org_match:
            data["org"] = org_match.group(1).strip()
        if tel_match:
            data["phone"] = tel_match.group(1).strip()
    # vCard format
    elif "BEGIN:VCARD" in payload.upper():
        fn_match = re.search(r"^FN:(.*?)$", payload, re.IGNORECASE | re.MULTILINE)
        org_match = re.search(r"^ORG:(.*?)$", payload, re.IGNORECASE | re.MULTILINE)
        tel_match = re.search(r"^TEL[^:]*:(.*?)$", payload, re.IGNORECASE | re.MULTILINE)
        if fn_match:
            data["name"] = fn_match.group(1).strip()
        if org_match:
            data["org"] = org_match.group(1).strip()
        if tel_match:
            data["phone"] = tel_match.group(1).strip()
    return data


_web_scrape_cache: Dict[str, Dict[str, str]] = {}


def scrape_web_context(url: str, timeout: float = 2.0) -> Dict[str, str]:
    """
    Paper 3 (Ridwansyah et al.) Web Scraping & Contextual Binding:
    Extracts high-value textual metadata (<title>, <meta description>, <h1>)
    from in-image QR URLs and binds them to the image's search index.
    Protected by SSRF firewall, in-memory cache, and strict timeout.
    """
    if url in _web_scrape_cache:
        return _web_scrape_cache[url]

    parsed = urllib.parse.urlparse(url)
    if parsed.scheme not in ("http", "https") or not parsed.netloc:
        return {}

    # SSRF Firewall: Block private/internal addresses
    host = parsed.netloc.lower().split(":")[0]
    if host in ("localhost", "127.0.0.1") or host.startswith(("192.168.", "10.", "172.16.", "172.17.", "172.18.", "172.19.", "172.2", "172.3", "169.254.")):
        return {}

    result = {}
    try:
        req = urllib.request.Request(
            url,
            headers={"User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) DocuLensAI/5.0 WebContextFetcher"}
        )
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            final_url = resp.geturl() or url
            if final_url != url:
                result["final_url"] = final_url
            content_type = resp.headers.get("Content-Type", "")
            if "text/html" in content_type:
                html_bytes = resp.read(65536)
                html_text = html_bytes.decode("utf-8", errors="ignore")

                def _meta_content(attr_name: str, attr_val: str) -> str:
                    m = re.search(
                        rf'<meta[^>]*{attr_name}=["\']{attr_val}["\'][^>]*content=["\'](.*?)["\']',
                        html_text,
                        re.IGNORECASE | re.DOTALL,
                    )
                    if not m:
                        m = re.search(
                            rf'<meta[^>]*content=["\'](.*?)["\'][^>]*{attr_name}=["\']{attr_val}["\']',
                            html_text,
                            re.IGNORECASE | re.DOTALL,
                        )
                    return re.sub(r"\s+", " ", m.group(1)).strip() if m else ""

                def _is_login_wall(txt: str) -> bool:
                    tl = txt.lower().strip()
                    return any(
                        bad in tl
                        for bad in (
                            "login • instagram",
                            "log in or sign up",
                            "sign up | linkedin",
                            "linkedin login",
                            "log into facebook",
                            "just a moment",
                            "attention required",
                        )
                    )

                title_match = re.search(r"<title[^>]*>(.*?)</title>", html_text, re.IGNORECASE | re.DOTALL)
                raw_title = re.sub(r"\s+", " ", title_match.group(1)).strip() if title_match else ""
                og_title = _meta_content("property", "og:title") or _meta_content("name", "twitter:title")
                chosen_title = og_title if (og_title and not _is_login_wall(og_title)) else raw_title
                if chosen_title and not _is_login_wall(chosen_title):
                    result["title"] = chosen_title

                desc = (
                    _meta_content("property", "og:description")
                    or _meta_content("name", "description")
                    or _meta_content("name", "twitter:description")
                )
                if desc and not _is_login_wall(desc):
                    result["description"] = desc

                h1_match = re.search(r"<h1[^>]*>(.*?)</h1>", html_text, re.IGNORECASE | re.DOTALL)
                if h1_match:
                    clean_h1 = re.sub(r"<[^>]+>", "", h1_match.group(1))
                    clean_h1 = re.sub(r"\s+", " ", clean_h1).strip()
                    if clean_h1 and not _is_login_wall(clean_h1):
                        result["header"] = clean_h1
    except Exception:
        pass

    _web_scrape_cache[url] = result
    return result


def enrich_qr_payload(payload: str, fetch_web: bool = True) -> Dict[str, Any]:
    """
    Enriches QR payload by:
    1. Parsing UPI payment URLs (case-insensitive parameters) for Merchant/Payee name, VPA, and Provider.
    2. Parsing EMVCo / BharatQR TLV payloads for Merchant Name (Tag 59).
    3. Parsing vCard / MeCard payloads for person / business identity.
    4. Guarding against identity hallucination when only an identifier is present.
    5. Paper 3 Web Scraping of URLs: extracts live page title, meta description, and headers.
    """
    cleaned = payload.strip()
    if not cleaned:
        return {
            "raw": "",
            "enriched_text": "",
            "merchants": [],
            "payees": [],
            "providers": [],
            "vpas": [],
            "is_payment": False,
        }

    merchants: List[str] = []
    payees: List[str] = []
    providers: List[str] = []
    vpas: List[str] = []
    details: List[str] = []
    web_title = ""
    web_desc = ""
    is_payment = False


    # Case 1: UPI Payment Link (PhonePe, Paytm, Google Pay, BHIM)
    if cleaned.lower().startswith("upi:"):
        is_payment = True
        try:
            parsed = urllib.parse.urlparse(cleaned)
            # Case-insensitive parameter extraction
            raw_qs = parsed.query
            params: Dict[str, List[str]] = {}
            for part in raw_qs.split("&"):
                if "=" in part:
                    k, v = part.split("=", 1)
                    k_clean = k.strip().lower()
                    v_clean = urllib.parse.unquote_plus(v.strip())
                    params.setdefault(k_clean, []).append(v_clean)

            pn = params.get("pn", [""])[0].strip()  # Payee / Merchant Name
            pa = params.get("pa", [""])[0].strip()  # VPA
            tn = params.get("tn", [""])[0].strip()  # Note
            mc = params.get("mc", [""])[0].strip()  # Merchant Category Code

            if pa:
                vpas.append(pa)
                provider = _identify_provider_from_vpa_or_url(pa, cleaned)
                if provider:
                    providers.append(provider)

            # Assign merchant or payee name strictly if present
            if pn:
                # If merchant category code exists or MCC indicates business, categorize as merchant
                if mc or any(kw in pn.lower() for kw in ["chaat", "wala", "shop", "store", "hotel", "restaurant", "mart", "enterprise", "agency", "services"]):
                    merchants.append(pn)
                else:
                    payees.append(pn)
                    merchants.append(pn)  # Also indexable under merchant/payee
            elif pa and "@" in pa:
                local_part = pa.split("@", 1)[0]
                handle_tokens = _extract_handle_tokens(local_part)
                if handle_tokens:
                    inferred_name = " ".join(handle_tokens[:3])
                    payees.append(inferred_name)

            upi_info = []
            if pn:
                upi_info.append(f"Merchant/Payee: {pn}")
            elif payees:
                upi_info.append(f"Payee Handle: {payees[0]}")
            if pa:
                upi_info.append(f"UPI VPA: {pa}")
            if providers:
                upi_info.append(f"Provider: {', '.join(set(providers))}")
            if tn:
                upi_info.append(f"Payment Note: {tn}")
            upi_info.append("Payment Scanner | Pay Money")

            if upi_info:
                details.append(f"[UPI Payment Info: {' | '.join(upi_info)}]")
        except Exception:
            pass

    # Case 2: EMVCo / BharatQR Specification (starts with '000201')
    elif cleaned.startswith("000201"):
        is_payment = True
        try:
            tags = parse_emvco_tlv(cleaned)
            merchant_name = tags.get("59", "").strip()
            merchant_city = tags.get("60", "").strip()
            if merchant_name:
                merchants.append(merchant_name)
            
            # Inspect sub-tags 26-51 for UPI VPAs
            for t in range(26, 52):
                tag_str = f"{t:02d}"
                if tag_str in tags:
                    sub_val = tags[tag_str]
                    sub_tlv = parse_emvco_tlv(sub_val)
                    sub_vpa = sub_tlv.get("01", "")
                    if "@" in sub_vpa:
                        vpas.append(sub_vpa)
                        prov = _identify_provider_from_vpa_or_url(sub_vpa, cleaned)
                        if prov:
                            providers.append(prov)

            bqr_info = []
            if merchant_name:
                bqr_info.append(f"Merchant: {merchant_name}")
            if merchant_city:
                bqr_info.append(f"City: {merchant_city}")
            if vpas:
                bqr_info.append(f"VPA: {', '.join(vpas)}")
            if providers:
                bqr_info.append(f"Provider: {', '.join(set(providers))}")

            if bqr_info:
                bqr_info.append("Payment Scanner | Pay Money")
                details.append(f"[BharatQR / EMVCo Info: {' | '.join(bqr_info)}]")
        except Exception:
            pass

    # Case 3: Contact Card (vCard / MeCard)
    elif "BEGIN:VCARD" in cleaned.upper() or cleaned.upper().startswith("MECARD:"):
        card_data = parse_vcard_or_mecard(cleaned)
        if card_data.get("name"):
            payees.append(card_data["name"])
        if card_data.get("org"):
            merchants.append(card_data["org"])
        card_info = [f"{k.capitalize()}: {v}" for k, v in card_data.items() if v]
        if card_info:
            details.append(f"[Contact Card: {' | '.join(card_info)}]")

    # Case 4: Web URL (Google Forms, Websites, Shop Links) - Fast local parsing (0ms)
    target_url = cleaned
    if not cleaned.lower().startswith(("http://", "https://", "upi:")) and not cleaned.startswith("000201"):
        if cleaned.lower().startswith("www.") or any(domain_ext in cleaned.lower() for domain_ext in [".com", ".in", ".org", ".net", ".io", ".app", ".gle", ".co", ".store", ".shop"]):
            target_url = f"https://{cleaned}"

    if target_url.lower().startswith(("http://", "https://")):
        try:
            parsed_u = urllib.parse.urlparse(target_url)
            domain = parsed_u.netloc.lower().replace("www.", "").strip()
            path_segments = [seg for seg in parsed_u.path.split("/") if seg.strip()]
            path_kw = [tok for tok in re.split(r"[/_\-\.\?&=]+", parsed_u.path) if len(tok) >= 3 and not tok.isdigit()]

            social_platform = next(
                (label for dom, label in _SOCIAL_DOMAIN_MAP.items() if domain == dom or domain.endswith(f".{dom}")),
                None,
            )
            if social_platform:
                handle_seg = next(
                    (seg for seg in path_segments if seg.lower() not in _SOCIAL_GENERIC_SEGMENTS),
                    "",
                )
                handle_tokens = _extract_handle_tokens(handle_seg)
                social_parts = [f"Social Profile: {social_platform}"]
                if handle_seg:
                    social_parts.append(f"Handle: {handle_seg}")
                if handle_tokens:
                    readable = " ".join(handle_tokens[:3])
                    social_parts.append(f"Name: {readable}")
                    if readable not in payees:
                        payees.append(readable)
                details.append(f"[{' | '.join(social_parts)}]")

            web_summary = []
            if domain:
                web_summary.append(f"Domain: {domain}")
            if path_kw:
                web_summary.append(f"Keywords: {' '.join(path_kw[:4])}")
            if web_summary:
                details.append(f"[Web Link: {' | '.join(web_summary)}]")
        except Exception:
            pass

        if fetch_web:
            web_data = scrape_web_context(target_url, timeout=2.0)
            final_url = web_data.get("final_url", "")
            if final_url and final_url != target_url:
                try:
                    pf = urllib.parse.urlparse(final_url)
                    f_dom = pf.netloc.lower().replace("www.", "").strip()
                    f_segs = [seg for seg in pf.path.split("/") if seg.strip()]
                    f_soc = next(
                        (label for dom, label in _SOCIAL_DOMAIN_MAP.items() if f_dom == dom or f_dom.endswith(f".{dom}")),
                        None,
                    )
                    if f_soc:
                        f_handle = next((s for s in f_segs if s.lower() not in _SOCIAL_GENERIC_SEGMENTS), "")
                        f_tokens = _extract_handle_tokens(f_handle)
                        if f_tokens:
                            readable = " ".join(f_tokens[:3])
                            details.append(f"[Redirected {f_soc}: {f_handle} | Name: {readable}]")
                            if readable not in payees:
                                payees.append(readable)
                except Exception:
                    pass
            web_title = web_data.get("title", "")
            web_desc = web_data.get("description", "")
            if web_title:
                details.append(f"[Web Title: {web_title}]")
            if web_desc:
                details.append(f"[Web Description: {web_desc}]")
            if web_data.get("header") and web_data.get("header") != web_title:
                details.append(f"[Header: {web_data['header']}]")

    # Assemble enriched textual representation
    enriched_text = f"{cleaned} {' '.join(details)}".strip()

    return {
        "raw": cleaned,
        "enriched_text": enriched_text,
        "merchants": sorted(list(set(merchants))),
        "payees": sorted(list(set(payees))),
        "providers": sorted(list(set(providers))),
        "vpas": sorted(list(set(vpas))),
        "is_payment": is_payment,
        "web_title": web_title,
        "web_description": web_desc,
    }



def _get_aruco_detector():
    """Lazy instantiation of QRCodeDetectorAruco if available in opencv-contrib / opencv >= 4.7.0."""
    if hasattr(cv2, "QRCodeDetectorAruco"):
        try:
            return cv2.QRCodeDetectorAruco()
        except Exception:
            return None
    return None


def extract_qr_payloads(
    image_input: Union[str, Path, np.ndarray],
    fetch_web: bool = True,
) -> Dict[str, Any]:
    """
    Robust Dual-Detector QR Engine:
    1. Primary: cv2.QRCodeDetectorAruco (resilient against perspective, blur, and occlusions).
    2. Fallback: cv2.QRCodeDetector with multi-pass preprocessing (CLAHE, Otsu, 1.5x upscaling, multi-angle rotations).
    3. Retains individual bounding box coordinates and extracts structured merchant/payee metadata.
    """
    try:
        if isinstance(image_input, (str, Path)):
            img = cv2.imread(str(image_input))
        else:
            img = image_input

        if img is None:
            return {
                "has_qr": False,
                "count": 0,
                "payloads": [],
                "enriched_payloads": [],
                "merchants": [],
                "payees": [],
                "providers": [],
                "vpas": [],
                "qr_summary": "",
                "qr_objects": [],
            }

        h_orig, w_orig = img.shape[:2]
        decoded_entries: List[Dict[str, Any]] = []  # List of {"payload": str, "points": np.ndarray}
        seen_payloads = set()

        # Pass 0: High-accuracy ZXing-CPP decoder (handles stylized GPay/PhonePe/WhatsApp QRs)
        try:
            import zxingcpp
            for zres in zxingcpp.read_barcodes(img):
                val = str(getattr(zres, "text", "") or "").strip()
                if val and val not in seen_payloads:
                    pos = getattr(zres, "position", None)
                    pts = None
                    if pos is not None:
                        pts = np.array([
                            [pos.top_left.x, pos.top_left.y],
                            [pos.top_right.x, pos.top_right.y],
                            [pos.bottom_right.x, pos.bottom_right.y],
                            [pos.bottom_left.x, pos.bottom_left.y],
                        ], dtype=np.float32)
                    seen_payloads.add(val)
                    decoded_entries.append({"payload": val, "points": pts, "method": "zxingcpp"})
        except Exception:
            pass

        aruco_detector = _get_aruco_detector()
        standard_detector = cv2.QRCodeDetector()

        def _try_detect(detector, canvas, tag=""):
            if detector is None or canvas is None:
                return
            try:
                retval, decoded_info, points, _ = detector.detectAndDecodeMulti(canvas)
                if retval and decoded_info:
                    for i, info in enumerate(decoded_info):
                        val = str(info).strip()
                        if val and val not in seen_payloads:
                            pts = points[i] if (points is not None and len(points) > i) else None
                            seen_payloads.add(val)
                            decoded_entries.append({"payload": val, "points": pts, "method": f"{tag}_multi"})
            except Exception:
                pass

            if not decoded_entries:
                try:
                    single_val, pts, _ = detector.detectAndDecode(canvas)
                    val = str(single_val).strip()
                    if val and val not in seen_payloads:
                        seen_payloads.add(val)
                        decoded_entries.append({"payload": val, "points": pts, "method": f"{tag}_single"})
                except Exception:
                    pass

        # Pass 1: Try QRCodeDetectorAruco on original image
        if aruco_detector:
            _try_detect(aruco_detector, img, "aruco_native")

        # Pass 2: Try standard QRCodeDetector on original image
        if not decoded_entries:
            _try_detect(standard_detector, img, "standard_native")

        # Pass 3: Preprocessed Variants (CLAHE contrast boost & Otsu threshold)
        if not decoded_entries:
            gray = cv2.cvtColor(img, cv2.COLOR_BGR2GRAY) if len(img.shape) == 3 else img.copy()
            clahe = cv2.createCLAHE(clipLimit=3.0, tileGridSize=(8, 8))
            enhanced_gray = clahe.apply(gray)
            _try_detect(standard_detector, enhanced_gray, "clahe")

            if not decoded_entries:
                _, otsu = cv2.threshold(gray, 0, 255, cv2.THRESH_BINARY + cv2.THRESH_OTSU)
                _try_detect(standard_detector, otsu, "otsu")

        # Pass 4: 1.5x Upscaling for tiny QR codes in large documents
        if not decoded_entries and max(h_orig, w_orig) < 2500:
            upscaled = cv2.resize(img, (int(w_orig * 1.5), int(h_orig * 1.5)), interpolation=cv2.INTER_CUBIC)
            if aruco_detector:
                _try_detect(aruco_detector, upscaled, "aruco_upscaled")
            if not decoded_entries:
                _try_detect(standard_detector, upscaled, "standard_upscaled")

        # Pass 5: Multi-orientation scan (90° CW, 180°, 270° CW)
        if not decoded_entries:
            rotations = [cv2.ROTATE_90_CLOCKWISE, cv2.ROTATE_180, cv2.ROTATE_90_COUNTERCLOCKWISE]
            for rot_code in rotations:
                rot_img = cv2.rotate(img, rot_code)
                _try_detect(standard_detector, rot_img, "rotated")
                if decoded_entries:
                    break

        has_qr = len(decoded_entries) > 0
        payloads = [e["payload"] for e in decoded_entries]

        # Enrich payloads
        all_merchants = []
        all_payees = []
        all_providers = []
        all_vpas = []
        enriched_payloads = []
        qr_objects = []

        for e in decoded_entries:
            p = e["payload"]
            enr = enrich_qr_payload(p, fetch_web=fetch_web)
            enriched_payloads.append(enr["enriched_text"])

            all_merchants.extend(enr["merchants"])
            all_payees.extend(enr["payees"])
            all_providers.extend(enr["providers"])
            all_vpas.extend(enr["vpas"])

            # Compute bounding box
            pts = e.get("points")
            bbox = {}
            norm_bbox = {}
            if pts is not None:
                try:
                    pts_arr = np.array(pts, dtype=np.int32).reshape(-1, 2)
                    x, y, bw, bh = cv2.boundingRect(pts_arr)
                    # Guard bounds
                    x = max(0, min(x, w_orig - 1))
                    y = max(0, min(y, h_orig - 1))
                    bw = max(1, min(bw, w_orig - x))
                    bh = max(1, min(bh, h_orig - y))
                    bbox = {"x": int(x), "y": int(y), "width": int(bw), "height": int(bh)}
                    norm_bbox = {
                        "x": round(x / float(w_orig), 4),
                        "y": round(y / float(h_orig), 4),
                        "width": round(bw / float(w_orig), 4),
                        "height": round(bh / float(h_orig), 4),
                    }
                except Exception:
                    bbox = {}
                    norm_bbox = {}

            # Construct label
            label = "QR Code"
            if enr["merchants"]:
                label = f"QR: {enr['merchants'][0]}"
            elif enr["payees"]:
                label = f"QR: {enr['payees'][0]}"
            elif enr["providers"]:
                label = f"QR: {enr['providers'][0]}"

            qr_objects.append({
                "type": "qr_code",
                "label": label,
                "data": p,
                "location_desc": "Embedded QR Code",
                "confidence": 1.0,
                "bbox": bbox,
                "normalized_bbox": norm_bbox,
                "merchant": enr["merchants"][0] if enr["merchants"] else None,
                "payee": enr["payees"][0] if enr["payees"] else None,
                "provider": enr["providers"][0] if enr["providers"] else None,
            })

        summary = " | ".join(enriched_payloads) if has_qr else ""

        enriched_info = {
            "has_qr": has_qr,
            "count": len(payloads),
            "payloads": payloads,
            "merchants": sorted(list(set(all_merchants))),
            "payees": sorted(list(set(all_payees))),
            "providers": sorted(list(set(all_providers))),
            "vpas": sorted(list(set(all_vpas))),
            "summary": summary,
        } if has_qr else None

        return {
            "detected": has_qr,
            "has_qr": has_qr,
            "count": len(payloads),
            "payloads": payloads,
            "enriched_payloads": enriched_payloads,
            "merchants": sorted(list(set(all_merchants))),
            "payees": sorted(list(set(all_payees))),
            "providers": sorted(list(set(all_providers))),
            "vpas": sorted(list(set(all_vpas))),
            "qr_summary": summary,
            "qr_objects": qr_objects,
            "enriched": enriched_info,
        }
    except Exception as e:
        print(f"[QR Engine] Extraction error: {e}")
        return {
            "detected": False,
            "has_qr": False,
            "count": 0,
            "payloads": [],
            "enriched_payloads": [],
            "merchants": [],
            "payees": [],
            "providers": [],
            "vpas": [],
            "qr_summary": "",
            "qr_objects": [],
            "enriched": None,
        }


