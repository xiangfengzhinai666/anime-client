"""Build the small guest-viewing index from bangumi-data's dist/data.json.
Usage: python scripts/build_guest_catalog.py path/to/data.json YYYY-MM-DD
See NOTICE.md for source and license. No HTTP requests or video files.
"""
import datetime
import json
import re
import sys
from collections import Counter
from pathlib import Path

# Never copy arbitrary provider URLs. Keep IDs only for supported channels.
SITES = ("ani_one", "muse_tw", "muse_hk", "ani_one_asia", "abema")
MEMBER = re.compile("會員|会员|Premium|ULTRA|付費|付费|有料|要登录|要登入", re.I)


def ready(date, cutoff):
    return bool(date and date[:10] <= cutoff)


def build(items, cutoff):
    owners = Counter((s['site'], s['id']) for a in items for s in a['sites']
                     if s['site'] in SITES and s.get('id'))
    rows = []
    for a in items:
        if a['type'] not in ('tv', 'web') or not ready(a['begin'], cutoff):
            continue
        ids = [str(s['id']) for s in a['sites'] if s['site'] == 'aniList']
        if len(ids) != 1 or not re.fullmatch(r'[1-9][0-9]*', ids[0]):
            continue
        links = {}
        for s in a['sites']:
            site, code = s['site'], s.get('id', '')
            if site not in SITES or s.get('url') or owners[site, code] != 1:
                continue
            if MEMBER.search(s.get('comment', '')) or MEMBER.search(a.get('comment', '')):
                continue
            if s.get('begin') and not ready(s['begin'], cutoff):
                continue
            pattern = r'[0-9]+-[0-9]+' if site == 'abema' else r'PL[A-Za-z0-9_-]{32}'
            if re.fullmatch(pattern, code):
                links[site] = code
        if not links:
            continue
        names = a.get('titleTranslate', {})
        titles = names.get('zh-Hans', []) + [a['title']] + names.get('zh-Hant', []) + names.get('en', [])
        titles = list(dict.fromkeys(t.strip() for t in titles if t.strip()))
        if titles:
            rows.append(dict(id=ids[0], start=a['begin'][:10], names=titles,
                             links={k: links[k] for k in SITES if k in links}))
    counts = Counter(row['id'] for row in rows)
    return sorted((r for r in rows if counts[r['id']] == 1),
                  key=lambda r: r['start'], reverse=True)


if __name__ == '__main__':
    raw = json.loads(Path(sys.argv[1]).read_text(encoding='utf8'))
    rows = build(raw['items'], datetime.date.fromisoformat(sys.argv[2]).isoformat())
    if not rows:
        raise ValueError("Empty catalog")
    dest = Path(__file__).resolve().parents[1] / 'assets' / 'guest.json'
    dest.write_text('[\n' + ',\n'.join(json.dumps(row, ensure_ascii=False, separators=(',', ':'))
                    for row in rows) + '\n]\n', encoding='utf8', newline='\n')
    print(len(rows), Counter(k for r in rows for k in r['links']))
