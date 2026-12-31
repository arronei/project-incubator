#!/usr/bin/env python3
"""Tests cloud/keeper.py against a made-up Google and GitHub. Starts nothing and needs no network."""
import base64, datetime as dt, io, json, os, re, sys, urllib.error, urllib.parse
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'cloud'))
import keeper as k

SETTINGS = {'mode': 'on', 'limit': 100, 'disk': 24, 'prices': {'60': 0.5, '90': 0.85}}
count = bad = 0


def check(what, got, want):
    global count, bad
    count += 1
    if got != want:
        bad += 1; print(f'FAIL {what}\n     got  {got}\n     want {want}')


def pacific(text):
    return dt.datetime.fromisoformat(text).replace(tzinfo=k.PACIFIC).astimezone(k.UTC)


class World:
    """on: the times that the machine was on, as (from, to or None, cores)."""
    google_token = github_token = ''; compute = 'https://compute.googleapis.com/z/us-central1-a'; monitoring = 'https://monitoring.googleapis.com/p'; repo = 'https://api.github.com/r'

    def __init__(self, now, on=(), **settings):
        self.now = pacific(now); self.files, self.issues, self.notes, self.calls, self.commits = {}, [], {}, [], []
        self.none_free = set(); self.start_error = 'ZONE_RESOURCE_POOL_EXHAUSTED'; self.settings = {**SETTINGS, **settings}; self.blind = False; self.busy = 0
        self.on = [[pacific(a), b and pacific(b), c] for a, b, c in on]
        self.vm = {'id': '42', 'name': 'm', 'status': 'TERMINATED', 'machineType': 'x/c3d-highcpu-90', 'labelFingerprint': 'f',
                   'scheduling': {'provisioningModel': 'SPOT', 'instanceTerminationAction': 'STOP', 'maxRunDuration': {'seconds': '14400'}}}

    def machine(self):
        vm = json.loads(json.dumps(self.vm))
        if self.on:
            vm['lastStartTimestamp'] = self.on[-1][0].isoformat()
            if self.on[-1][1]: vm['lastStopTimestamp'] = self.on[-1][1].isoformat()
            else: vm['status'] = 'RUNNING'
        return vm

    def sleep(self, seconds): pass
    def fail(self, code): raise urllib.error.HTTPError('https://api.github.com/x', code, 'x', {}, io.BytesIO(b'no'))

    def call(self, method, url, body=None):
        path = urllib.parse.unquote(url)
        if method != 'GET' and 'googleapis' in url: self.calls.append((url.rsplit('/', 1)[1], (body or {}).get('machineType', '').rsplit('/', 1)[-1]) if url.endswith('Type') else url.rsplit('/', 1)[1])
        if 'monitoring' in url:
            if 'instance_id="42"' not in path: self.fail(400)
            points = []; q = urllib.parse.parse_qs(urllib.parse.urlsplit(url).query); t, end = k.when(q['interval.startTime'][0]), k.when(q['interval.endTime'][0]) - dt.timedelta(minutes=4)
            while t < end and not self.blind:
                n = t + dt.timedelta(minutes=5)
                for a, b, c in self.on:
                    if a < n and (b or self.now) > t: points.append({'interval': {'endTime': n.isoformat()}, 'value': {'doubleValue': c}}); break
                t = n
            return {'timeSeries': [{'points': points}]} if points else {}
        if '/instances/m' in url:
            what = url.rsplit('/', 1)[1]
            if what == 'm': return self.machine()
            if what == 'setMachineType': self.vm['machineType'] = body['machineType']
            if what == 'setLabels': self.vm['labels'] = body['labels']
            if what == 'stop': self.on[-1][1] = self.now
            if what == 'start':
                cores = int(self.vm['machineType'].rsplit('-', 1)[1])
                if cores in self.none_free: return {'name': 'op', 'status': 'DONE', 'error': {'errors': [{'code': self.start_error}]}}
                self.on.append([self.now, None, cores])
            return {'name': 'op', 'status': 'RUNNING'}
        if '/operations/' in url: return {'name': 'op', 'status': 'DONE'}
        if m := re.search(r'/contents/([^?]+)', path):
            if method == 'GET':
                if m[1] not in self.files: self.fail(404)
                return {'content': base64.encodebytes(json.dumps(self.files[m[1]]).encode()).decode(), 'sha': 's'}
            if self.busy: self.busy -= 1; self.fail(409)
            check('commit has the old version', body.get('sha'), 's' if m[1] in self.files else None)
            self.files[m[1]] = json.loads(base64.b64decode(body['content'])); self.commits.append(body['message']); return {}
        if m := re.search(r'/issues/(\d+)/comments', path):
            notes = self.notes.setdefault(int(m[1]), [])
            if method == 'POST': notes.append({'user': {'id': 1}, 'body': body['body']})
            return notes if 'page=1' in path or method == 'POST' else []
        if path.endswith('/issues'): self.issues.insert(0, {'number': len(self.issues) + 1, 'state': 'open', **body}); return {}
        if '/issues?' in path: return self.issues
        raise AssertionError(f'{method} {url}')

    def look(self, at=None):
        if at: self.now = pacific(at)
        self.calls = []; keeper = k.Keeper(self, k.read_settings(json.dumps(self.settings)), 'm', self.now)
        keeper.say = keeper.said.append; k.look(keeper); self.said = keeper.said; return [c for c in self.calls if c != 'setLabels']

    def off(self, at): self.on[-1][1] = pacific(at)
    def status(self, at, outcome, night, path='status/linux-2.json'): self.files[path] = {'time': k.stamp(pacific(at)), 'night': night, 'outcome': outcome, 'build': {'state': 'ok', 'finished': 'x', 'note': ''}}
    def runs(self): return self.files['runs/linux-2.json']
    def says(self, text, by=k.OWNER, app=None): self.notes.setdefault(1, []).append({'user': {'id': by}, 'body': text, 'performed_via_github_app': app})
    def told(self): return [i['title'] for i in self.issues]


# An ordinary night
w = World('2027-01-05T17:37')
check('before 6 PM nothing starts', (w.look(), w.files), ([], {}))
check('at 6 PM it starts', w.look('2027-01-05T18:07'), ['start'])
check('the machine finds the file', (w.runs()['night'], w.runs()['time'], w.runs()['started'], w.runs()['starts']), ('2027-01-05', '2027-01-06T02:07:00Z', True, 1))
check('it goes on', w.look('2027-01-05T18:37'), [])
w.status('2027-01-05T19:20', 'finished', '2027-01-05')
check('its repeats have time', w.look('2027-01-05T20:37'), [])
w.off('2027-01-05T20:10')
check('done: no second start', (w.look('2027-01-05T21:07'), w.look('2027-01-06T01:07'), w.runs()['skipped']), ([], [], []))
check('next night', w.look('2027-01-06T18:07'), ['start'])
check('the month so far is counted', (w.vm['labels'], w.told()), ({'limit': '100', 'limit-month': '2027-01'}, []))
w.status('2027-01-06T19:00', 'finished', '2027-01-06')
check('left on after its run: stopped', w.look('2027-01-06T20:47'), ['stop'])

# Google takes it away
w = World('2027-01-05T18:07'); w.look(); w.off('2027-01-05T18:50'); w.status('2027-01-05T18:20', 'running', '2027-01-05')
check('taken away: started again', (w.look('2027-01-05T19:07'), w.runs()['starts']), (['start'], 2))
w.off('2027-01-05T23:50')
check('also after midnight', (w.look('2027-01-06T00:37'), w.runs()['night'], w.runs()['skipped']), (['start'], '2027-01-05', []))
w.off('2027-01-06T01:50')
check('but not in the morning', w.look('2027-01-06T08:37'), [])
w = World('2027-01-05T18:07'); w.look()
for n in range(5): w.off(f'2027-01-05T18:{20 + n * 4}'); w.look(f'2027-01-05T18:{22 + n * 4}')
check('five starts a night at most', len(w.on), 5)

# None free
w = World('2027-01-05T18:07'); w.none_free = {90, 60}
check('none free', (w.look(), w.look('2027-01-05T18:37'), w.runs()['starts'], w.runs()['started']), (['start'], ['start'], 0, False))
check('after an hour the smaller size too', w.look('2027-01-05T19:07'), ['start', ('setMachineType', 'c3d-highcpu-60'), 'start'])
w.none_free = {90}
check('and the bigger one first', w.look('2027-01-05T19:37'), [('setMachineType', 'c3d-highcpu-90'), 'start', ('setMachineType', 'c3d-highcpu-60'), 'start'])
check('never at the regular price', (w.vm['scheduling']['provisioningModel'], w.runs()['starts']), ('SPOT', 1))
w = World('2027-01-05T23:37'); w.none_free = {90, 60}; w.look(); w.status('2027-01-04T20:00', 'finished', '2027-01-04')
check('at midnight the night is skipped', (w.look('2027-01-06T00:07'), w.runs()['skipped'], w.told()), ([], ['2027-01-05'], []))
check('the health page says so', w.files['status/linux-2.json']['build']['state'], 'skipped')
check('once', (w.look('2027-01-06T00:37'), len([c for c in w.commits if 'skipped' in c])), ([], 2))
for day in (6, 7, 8): w.look(f'2027-01-0{day}T23:37'); w.look(f'2027-01-0{day + 1}T00:07')
check('after three nights it asks, once', w.told(), ['Three nights without a nightly run'])
w = World('2027-01-05T18:07'); w.none_free = {90}; w.start_error = 'QUOTA_EXCEEDED'; w.look(); w.look('2027-01-05T18:37')
check('another reason is told once a day', (w.told(), sum(map(len, w.notes.values()))), (["The nightly run's start and stop job has a problem"], 0))

# The limit. $76 is about 89 hours with 90 cores
old = [('2027-01-02T00:00', '2027-01-04T00:00', 90)]
w = World('2027-01-05T18:07', old)
check('48 hours: no word', (w.look(), w.told()), (['start'], []))
w = World('2027-01-05T18:07', [('2027-01-01T01:00', '2027-01-03T20:00', 90)])
check('at 80% it says so and goes on', (w.look(), w.told()), (['start'], ['January: 80% of the limit is spent']))
w.look('2027-01-05T18:37')
check('once', (len(w.issues), w.notes[1] if 1 in w.notes else []), (1, []))
w.on[-1][0] = pacific('2027-01-05T00:00'); w.off('2027-01-05T23:00'); w.on.append([pacific('2027-01-05T23:01'), None, 90])
check('at the limit it stops the machine', (w.look('2027-01-05T23:37'), len(w.notes[1])), (['stop'], 1))
check('and stays off', (w.look('2027-01-06T18:07'), len(w.notes[1])), ([], 1))
w.says('limit 500', by=7); check("someone else's answer counts for nothing", w.look('2027-01-06T18:09'), [])
w.says('limit 200', app={'id': 1}); check('nor an app\'s', w.look('2027-01-06T18:10'), [])
w.says('limit 1300'); check('nor a slip of the finger', (w.look('2027-01-06T18:11'), 'three times' in w.notes[1][-1]['body']), ([], True))
w.says('thanks!\n\nLimit $130.'); check('a raised limit counts', (w.look('2027-01-06T18:12'), w.vm['labels']['limit']), (['start'], '130'))
w.off('2027-01-06T19:00'); w.status('2027-01-06T18:55', 'finished', '2027-01-06')
w.says('wait'); check('wait', w.look('2027-01-07T18:07'), [])
check('next month starts at the usual limit', (w.look('2027-02-01T18:07'), w.vm['labels']), (['start'], {'limit': '100', 'limit-month': '2027-02'}))
w = World('2027-01-05T10:00', [('2027-01-01T01:00', None, 90)]); w.on[0][0] = pacific('2027-01-01T01:00')
check('a machine that someone started counts and stops too', w.look(), ['stop'])
w = World('2027-01-05T18:07', [('2027-01-01T01:00', '2027-01-04T18:00', 90)])
check('nothing starts for less than an hour', (w.look(), w.told()), ([], ['January: 80% of the limit is spent']))
w = World('2027-01-05T18:07', [('2026-12-30T00:00', '2027-01-01T10:00', 90)]); s = k.Keeper(w, k.read_settings(json.dumps(SETTINGS)), 'm', w.now)
check('the month begins at midnight Pacific', [round(x, 2) for x in s.cost(w.machine())], [32.5, 10.0])
w = World('2027-01-05T18:07', [('2027-01-02T00:00', '2027-01-02T10:00', 60)]); s = k.Keeper(w, k.read_settings(json.dumps(SETTINGS)), 'm', w.now)
check('each size has its price', round(s.cost({**w.machine()})[0], 2), 29.0)
check('an unknown size counts as dear', round(s.price(180), 2), 1.7)

# What isn't as it should be
w = World('2027-01-05T18:07', [('2027-01-05T02:00', '2027-01-05T10:00', 90)]); w.blind = True
check('hours that Google lost: nothing starts', (w.look(), w.told()), ([], ["The nightly run's start and stop job has a problem"]))
for what, change in {'regular price': {'provisioningModel': 'STANDARD'}, 'deletes': {'instanceTerminationAction': 'DELETE'}, '20 hours': {'maxRunDuration': {'seconds': '72000'}}, 'no limit': {'maxRunDuration': {}}}.items():
    w = World('2027-01-05T18:07'); w.vm['scheduling'].update(change); check(f'{what}: not started', w.look(), [])
w = World('2027-01-05T18:07'); w.busy = 2; check('another computer pushes at the same time', w.look(), ['start'])
w = World('2027-01-05T18:07', mode='off'); check('off', (w.look(), w.files), ([], {}))
w = World('2027-01-05T18:07', mode='trial', until='2027-01-05'); w.look(); w.off('2027-01-05T19:00'); w.status('2027-01-05T18:59', 'finished', '2027-01-05', 'trial/status/linux-2.json')
check('the trial reads its own status and ends', (w.look('2027-01-05T19:07'), w.look('2027-01-06T18:07'), w.look('2027-01-07T00:07'), w.runs()['skipped']), ([], [], [], []))
w = World('2027-01-05T18:07', [('2027-01-05T17:00', None, 90)])
check("someone's machine is on: the run goes there, once", (w.look(), w.runs()['started'], w.look('2027-01-05T18:37'), len(w.commits)), ([], False, [], 1))
w.status('2027-01-05T18:40', 'finished', '2027-01-05'); check('and it stays theirs', w.look('2027-01-05T22:37'), [])
for text in ('{}', '{"mode": "on", "limit": NaN, "disk": 1, "prices": {"90": 1, "60": 1}}', '{"mode": "on", "limit": 100, "disk": 1, "prices": {"90": 1}}'):
    try: k.read_settings(text); check(f'bad settings {text}', 'taken', 'refused')
    except (ValueError, AttributeError): check('bad settings', 1, 1)
# Summer time
w = World('2027-07-05T18:07'); check('summer', (w.look(), w.runs()['time']), (['start'], '2027-07-06T01:07:00Z'))

print(f'{count - bad} of {count} checks passed')
sys.exit(bad > 0)
