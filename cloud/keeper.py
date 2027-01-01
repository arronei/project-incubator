#!/usr/bin/env python3
"""Starts and stops the build machine for the nightly run, and holds it to the month's limit. .github/workflows/keeper.yml runs
it every 30 minutes from the private results repo, so nothing about costs is ever public. It can start, stop and resize this one
machine and read how long it ran. It can't run anything on it: the machine's own timer (cloud/night.sh) looks for the file
runs/<label>.json, which is written here just before a start.

Each time, in this order:
  1. what the month has cost: every minute that the machine was on, for any reason, as Google Monitoring has it, plus the disk;
  2. at the limit: stops the machine if it's on. An issue in the results repo says so at 80% and at the limit, and asks how to go on;
  3. stops a machine that this job started and that is still on long after its run ended;
  4. starts the machine if tonight's run isn't done, but only a Spot machine that stops by itself within 4 hours. When Google has
     none free it tries until midnight, with the smaller size too after an hour, and then the night is skipped.
Whatever can't be read or looks wrong means that nothing is started.

Settings are in the results repo's variables, which a key that can write to the repo can't change:
  CLOUD_PROJECT, CLOUD_ZONE, CLOUD_VM, CLOUD_PROVIDER, CLOUD_ACCOUNT
  CLOUD_SETTINGS   {"mode": "off" | "trial" | "on", "until": "2027-01-08",   the last night, optional
                    "limit": <a month, USD>, "disk": <a month>, "prices": {"90": <an hour with 90 cores>, ...},
                    "sizes": ["c3d-highcpu-90", "c3d-highcpu-60"], "label": "linux-2"}
In an answer to the issue, only from the owner: "limit 130" for this month, or "wait", "local" or "remote".
"""
import base64, datetime as dt, json, math, os, re, time, urllib.error, urllib.parse, urllib.request
from zoneinfo import ZoneInfo

PACIFIC = ZoneInfo('America/Los_Angeles')   # Google's bills go by it too
UTC = dt.timezone.utc
OWNER = 4141737                             # the GitHub account whose answers count
START, MIDNIGHT, MORNING = 18, 24, 32       # hours after the night's date began: when a run may begin, no longer begin, and no longer go on
MAX_RUN = 4 * 3600
STARTS = 5                                  # a night, after Google took the machine away
DONE = ('finished', 'failed')
AUTHOR = {'name': 'Arron Eicholz', 'email': '4141737+arronei@users.noreply.github.com'}


class Http:
    """Google's and GitHub's REST interfaces."""
    def __init__(self, env):
        self.google_token, self.github_token = env['GOOGLE_TOKEN'], env['GITHUB_TOKEN']
        self.compute = f"https://compute.googleapis.com/compute/v1/projects/{env['CLOUD_PROJECT']}/zones/{env['CLOUD_ZONE']}"
        self.monitoring = f"https://monitoring.googleapis.com/v3/projects/{env['CLOUD_PROJECT']}"
        self.repo = f"https://api.github.com/repos/{env['GITHUB_REPOSITORY']}"

    def call(self, method, url, body=None):
        token = self.github_token if url.startswith('https://api.github.com/') else self.google_token
        request = urllib.request.Request(url, method=method, data=None if body is None else json.dumps(body).encode(),
                                         headers={'Authorization': f'Bearer {token}', 'Content-Type': 'application/json'})
        with urllib.request.urlopen(request, timeout=60) as answer:
            return json.loads(answer.read() or b'{}')

    def sleep(self, seconds):
        time.sleep(seconds)


def number(value, low, high):
    if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value) or not low <= value <= high:
        raise ValueError('a setting is missing or out of range')
    return value


def read_settings(text):
    s = json.loads(text)
    if s.get('mode') not in ('off', 'trial', 'on'):
        raise ValueError('mode is off, trial or on')
    number(s.get('limit'), 1, 1000), number(s.get('disk'), 0, 1000)
    if not s.get('prices'):
        raise ValueError('no prices')
    s['prices'] = {int(k): number(v, 0.01, 20) for k, v in s['prices'].items()}
    s.setdefault('sizes', ['c3d-highcpu-90', 'c3d-highcpu-60'])
    for size in s['sizes']:
        if int(re.fullmatch(r'c3d-highcpu-(\d+)', size)[1]) not in s['prices']:
            raise ValueError('a size has no price')
    s.setdefault('label', 'linux-2')
    if s['label'] not in ('linux-1', 'linux-2'):
        raise ValueError('an unknown label')
    if s.get('until'):
        dt.date.fromisoformat(s['until'])
    return s


def when(text):
    return dt.datetime.fromisoformat(text.replace('Z', '+00:00')) if text else None


def stamp(time):
    return time.astimezone(UTC).strftime('%Y-%m-%dT%H:%M:%SZ')


class Keeper:
    def __init__(self, http, settings, vm, now):
        self.http, self.set, self.vm_name, self.now = http, settings, vm, now
        self.local = now.astimezone(PACIFIC)
        self.month = self.local.strftime('%Y-%m')
        self.month_start = self.local.replace(day=1, hour=0, minute=0, second=0, microsecond=0)
        self.said = []

    def say(self, text):
        self.said.append(text); print(text, flush=True)

    # --- the machine
    def machine(self):
        return self.http.call('GET', f'{self.http.compute}/instances/{self.vm_name}')

    def change(self, path, body=None):
        """Waits for the end of an operation. Returns nothing, or why Google didn't do it."""
        done = self.http.call('POST', f'{self.http.compute}/instances/{self.vm_name}/{path}', body)
        for _ in range(60):
            if done.get('status') == 'DONE':
                break
            self.http.sleep(5)
            done = self.http.call('GET', f"{self.http.compute}/operations/{done['name']}")
        else:
            return 'NO_ANSWER'
        return ', '.join(e.get('code', '?') for e in done.get('error', {}).get('errors', [])) or None

    def price(self, cores):
        """An hour with that many cores. A size without a price counts as the dearest price for a core that there is."""
        return self.set['prices'].get(cores) or cores * max(p / c for c, p in self.set['prices'].items())

    def cost(self, vm):
        """What this month cost so far, and its machine hours."""
        step = 300
        query = [('filter', f'metric.type="compute.googleapis.com/instance/cpu/reserved_cores" AND resource.labels.instance_id="{int(vm["id"])}"'),
                 ('interval.startTime', stamp(self.month_start)), ('interval.endTime', stamp(self.now)),
                 ('aggregation.alignmentPeriod', f'{step}s'), ('aggregation.perSeriesAligner', 'ALIGN_MAX'), ('view', 'FULL'), ('pageSize', '100000')]
        cores = {}   # the end of each 5 minutes that it was on -> its cores
        token = ''
        while True:
            got = self.http.call('GET', f'{self.http.monitoring}/timeSeries?' + urllib.parse.urlencode(query + ([('pageToken', token)] if token else [])))
            for series in got.get('timeSeries', []):
                for point in series['points']:
                    value = point['value']; n = round(float(value.get('doubleValue', value.get('int64Value', 0))))
                    end = when(point['interval']['endTime']); cores[end] = max(n, cores.get(end, 0))
            token = got.get('nextPageToken')
            if not token:
                break
        hours = len(cores) * step / 3600; spent = sum(self.price(n) for n in cores.values()) * step / 3600
        # The machine's own times of its last start and stop. Monitoring is some minutes behind, and must not have missed that time.
        start, stop = when(vm.get('lastStartTimestamp')), when(vm.get('lastStopTimestamp'))
        if start:
            start = max(start, self.month_start); on = vm['status'] not in ('TERMINATED', 'SUSPENDED')
            end = self.now if on or not stop else stop
            seen = [t for t in cores if start < t <= end + dt.timedelta(seconds=step)]
            length = (end - start).total_seconds() / 3600; missing = length - len(seen) * step / 3600
            if missing > 0:
                hours += missing; spent += missing * self.price(self.cores(vm))
            if missing > 0.5 and (self.now - end).total_seconds() > 1800 or missing > 1:
                raise RuntimeError("Google Monitoring doesn't have the machine's last hours, so the month can't be counted")
        return self.set['disk'] + spent, hours

    @staticmethod
    def cores(vm):
        return int(re.search(r'-(\d+)$', vm['machineType'])[1])

    def unsafe(self, vm):
        """Why the machine must not be started, or nothing: only a Spot machine that turns itself off."""
        s = vm.get('scheduling', {})
        if s.get('provisioningModel') != 'SPOT':
            return "it isn't a Spot machine, so it would run at the regular price"
        if s.get('instanceTerminationAction') != 'STOP':
            return "Google would delete it instead of stopping it"
        if not 0 < int(s.get('maxRunDuration', {}).get('seconds', 0)) <= MAX_RUN:
            return "it has no time limit of 4 hours"

    # --- the results repo
    def read(self, path):
        try:
            got = self.http.call('GET', f'{self.http.repo}/contents/{path}?ref=main')
        except urllib.error.HTTPError as e:
            if e.code == 404:
                return {}, None
            raise
        try:
            value = json.loads(base64.b64decode(got['content']))
        except ValueError:
            value = {}
        return (value if isinstance(value, dict) else {}), got['sha']

    def write(self, path, value, message):
        for attempt in range(4):   # another computer may be sending its results
            sha = self.read(path)[1]
            try:
                self.http.call('PUT', f'{self.http.repo}/contents/{path}', {
                    'message': message, 'branch': 'main', 'author': AUTHOR, 'committer': AUTHOR, **({'sha': sha} if sha else {}),
                    'content': base64.b64encode((json.dumps(value, indent=2) + '\n').encode()).decode()})
                return
            except urllib.error.HTTPError as e:
                if e.code not in (409, 422) or attempt == 3:
                    raise
                self.http.sleep(3)

    def issue(self, key):
        """This job's issue with that mark, or nothing."""
        for i in self.http.call('GET', f'{self.http.repo}/issues?state=all&creator=github-actions%5Bbot%5D&per_page=100'):
            if f'<!-- {key} -->' in (i.get('body') or ''):
                return i

    def tell(self, key, title, text, mark=None):
        """One issue for each key. With a mark, another comment on it, once."""
        found = self.issue(key)
        if not found:
            self.http.call('POST', f'{self.http.repo}/issues', {'title': title, 'body': f'{text}\n\n<!-- {key} -->' + (f'\n<!-- {mark} -->' if mark else ''), 'assignees': ['arronei']})
            self.say(f'Told: {title}'); return
        if mark and f'<!-- {mark} -->' not in found['body'] and not any(f'<!-- {mark} -->' in (c['body'] or '') for c in self.comments(found)):
            self.http.call('POST', f"{self.http.repo}/issues/{found['number']}/comments", {'body': f'@arronei {text}\n\n<!-- {mark} -->'})
            if found['state'] == 'closed':
                self.http.call('PATCH', f"{self.http.repo}/issues/{found['number']}", {'state': 'open'})
            self.say(f'Told again: {title}')

    def comments(self, issue):
        every = []
        for page in range(1, 11):
            got = self.http.call('GET', f"{self.http.repo}/issues/{issue['number']}/comments?per_page=100&page={page}"); every += got
            if len(got) < 100:
                break
        return every

    def answer(self):
        """The month's limit and choice from the owner's comments. The last of each counts, and nobody else's does."""
        limit, choice = None, None; found = self.issue(f'limit-{self.month}')
        for c in self.comments(found) if found else []:
            if c['user']['id'] != OWNER or c.get('performed_via_github_app'):
                continue
            for line in c['body'].splitlines():
                if m := re.fullmatch(r'\s*limit:?\s+\$?(\d{1,4})\s*\.?\s*', line, re.I):
                    limit, choice = int(m[1]), None
                elif m := re.fullmatch(r'\s*(wait|local|remote)\s*\.?\s*', line, re.I):
                    choice = m[1].lower()
        most = 3 * self.set['limit']   # a slip of the finger
        if limit and limit > most:
            self.tell(f'limit-{self.month}', '', f"${limit} is more than three times the usual limit, so it isn't used. The most that an answer here can set is ${most:.0f}.", f'too-much-{limit}')
            limit = None
        return limit or self.set['limit'], choice

    # --- the night
    def night(self):
        """The night that this moment belongs to, and the hours since its date began."""
        date = (self.local - dt.timedelta(hours=12)).date()
        return date, (self.local.date() - date).days * 24 + self.local.hour + self.local.minute / 60

    def message(self, spent, limit, hours, nights):
        left = (self.month_start + dt.timedelta(days=32)).replace(day=1).date() - self.night()[0]
        each = (spent - self.set['disk']) / nights if nights else 1.25 * max(self.set['prices'].values())
        need = math.ceil((spent + each * left.days * 1.1) / 5) * 5
        return (f'This month cost ${spent:.2f} of ${limit:.0f} so far, with the disk: {hours:.1f} machine hours.\n\n'
                f'{left.days} nights are left in the month. They need a limit of about ${need}.\n\n'
                'Answer here with one of these, alone on a line:\n\n'
                f'- `limit {need}`: raises the limit for this month only. Any number works.\n'
                '- `local`: Local takes the nights until the 1st.\n'
                '- `remote`: Remote takes them, but only for changed patches.\n'
                '- `wait`: no nightly runs until the 1st.\n\n'
                "At the limit the machine is stopped and stays off until you answer. The nights are skipped until then.")

    def run(self):
        s = self.set; vm = self.machine(); on = vm['status'] not in ('TERMINATED', 'SUSPENDED')
        runs_path, status_path = f"runs/{s['label']}.json", f"{'trial/' if s['mode'] == 'trial' else ''}status/{s['label']}.json"
        runs, status = self.read(runs_path)[0], self.read(status_path)[0]
        spent, hours = self.cost(vm); limit, choice = self.answer()
        nights = len([n for n in runs.get('nights', []) if str(n).startswith(self.month)])
        self.say(f'{vm["status"]}, {spent / limit:.0%} of the month\'s limit')

        # The limit, also on the machine itself, where Google's budget stop reads it.
        label = {'limit': str(math.ceil(limit)), 'limit-month': self.month}
        if {k: vm.get('labels', {}).get(k) for k in label} != label:
            self.change('setLabels', {'labels': {**vm.get('labels', {}), **label}, 'labelFingerprint': vm['labelFingerprint']})
        full = spent >= limit
        if spent >= 0.8 * limit:
            self.tell(f'limit-{self.month}', f"{self.local:%B}: {'the limit is reached' if full else '80% of the limit is spent'}", self.message(spent, limit, hours, nights),
                      f"{'full' if full else 'near'}-{limit:.0f}")
        if full and on:
            self.say("At the limit: stopping the machine"); self.problem(self.change('stop')); return

        date, clock = self.night(); tonight = date.isoformat(); mine = runs.get('night') == tonight and runs.get('started')
        outcome = status.get('outcome') if status.get('night') == tonight else None
        if on:
            started = when(vm.get('lastStartTimestamp')); written = when(runs.get('time'))
            by_me = runs.get('started') and written and started and abs((started - written).total_seconds()) < 900
            ended = when(status.get('time')) if status.get('outcome') in DONE and status.get('time') and written and when(status['time']) > written else None
            if by_me and ended and (self.now - ended).total_seconds() > 100 * 60:   # an hour of repeats comes after the run
                self.say('Its run ended long ago: stopping the machine'); self.problem(self.change('stop'))
            elif vm['status'] == 'RUNNING' and not mine and not (runs.get('night') == tonight and runs.get('starts')) and self.wanted(date, clock, outcome, choice, full):
                # Someone else started it. The run can go there, and nobody's machine is turned off afterwards.
                self.begin(runs_path, runs, tonight, False); self.say("It's on already: tonight's run can start")
            return

        if s['mode'] == 'off':
            return
        if not self.wanted(date, clock, outcome, choice, full, mine):
            if not (outcome or mine) and clock >= MIDNIGHT and not (s.get('until') and tonight > s['until']) and tonight not in runs.get('skipped', []) and runs:
                self.skip(runs_path, status_path, runs, status, tonight, choice or full)
            return
        if limit - spent < self.price(self.cores_of(s['sizes'][0])):
            self.say('Less than an hour is left of the limit, so nothing starts')
            self.tell(f'limit-{self.month}', f'{self.local:%B}: the limit is reached', self.message(spent, limit, hours, nights), f'full-{limit:.0f}'); return
        if why := self.unsafe(vm):
            self.tell(f'unsafe-{self.month}', "The nightly run can't start its machine", f'The machine was not started, because {why}. The setup script (cloud/setup-keeper.sh) puts that right.')
            raise RuntimeError(f'not started: {why}')
        if vm['status'] != 'TERMINATED':
            return
        self.start(vm, runs_path, runs, tonight, mine)

    @staticmethod
    def cores_of(size):
        return int(size.rsplit('-', 1)[1])

    def problem(self, why):
        if why:
            raise RuntimeError(f"Google didn't do it: {why}")

    def wanted(self, date, clock, outcome, choice, full, mine=False):
        if self.set['mode'] == 'off' or outcome in DONE or choice or full or (self.set.get('until') and date.isoformat() > self.set['until']):
            return False
        return START <= clock < (MORNING if mine else MIDNIGHT)

    def begin(self, path, runs, tonight, started, **more):
        same = runs.get('night') == tonight
        new = {'format': 1, 'night': tonight, 'time': stamp(self.now), 'started': started, 'mode': self.set['mode'], 'starts': (runs.get('starts', 0) if same else 0) + 1, 'first_try': None,
               'nights': sorted({*map(str, runs.get('nights', [])), tonight})[-62:], 'skipped': runs.get('skipped', [])[-31:], **more}
        self.write(path, new, f'Night {tonight}'); return new

    def start(self, vm, path, runs, tonight, mine):
        s = self.set; same = runs.get('night') == tonight
        if same and runs.get('starts', 0) >= STARTS:
            self.say(f'Started {STARTS} times already tonight'); return
        first = when(runs.get('first_try')) if same else None; first = first or self.now
        sizes = s['sizes'] if (self.now - first).total_seconds() >= 3600 else s['sizes'][:1]
        # Written before the start, so that the machine finds it when it's up.
        new = self.begin(path, runs, tonight, True); why = None
        for size in sizes:
            if self.cores_of(size) != self.cores(vm):
                self.problem(self.change('setMachineType', {'machineType': f"zones/{self.http.compute.rsplit('/', 1)[1]}/machineTypes/{size}"}))
                vm['machineType'] = f'x/{size}'
            why = self.change('start')
            if not why:
                self.say(f'Started, with {self.cores(vm)} cores'); return
            self.say(f'Not started with {self.cores(vm)} cores: {why}')
        # As if it hadn't been: a run that was cut off is still cut off, and the others wait for the next look.
        back = {**runs} if same else {**new, 'started': False, 'starts': 0, 'nights': runs.get('nights', [])}
        self.write(path, {**back, 'first_try': stamp(first)}, f'Night {tonight}: none free')
        if not re.search('RESOURCE_POOL|STOCKOUT|RESOURCES_EXHAUSTED|NO_ANSWER', why):
            raise RuntimeError(f'not started: {why}')

    def skip(self, path, status_path, runs, status, tonight, chosen):
        skipped = [*runs.get('skipped', []), tonight][-31:]
        self.write(path, {**runs, 'skipped': skipped}, f'Night {tonight} skipped'); self.say('Tonight is skipped')
        if self.set['mode'] == 'on' and isinstance(status.get('build'), dict):   # for the health page
            build = {**status['build'], 'state': 'skipped', 'note': 'There was no run last night. The next one does the missed work'}
            self.write(status_path, {**status, 'time': stamp(self.now).replace('Z', '.000Z'), 'build': build}, 'Night skipped')
        date = dt.date.fromisoformat(tonight); last = [(date - dt.timedelta(days=n)).isoformat() for n in range(3)]
        if not chosen and all(n in skipped for n in last) and (date - dt.timedelta(days=3)).isoformat() not in skipped:
            self.tell(f'skipped-{tonight}', 'Three nights without a nightly run',
                      'Google had no discounted machine free on the last three nights, so nothing was built or tested.\n\n'
                      'It keeps trying every night, and the next run does the missed work. If you would rather have Local or Remote do it, say so in the project chat.')


def main():
    env = os.environ
    settings = read_settings(env['CLOUD_SETTINGS'])
    look(Keeper(Http(env), settings, re.fullmatch(r'[a-z][a-z0-9-]*', env['CLOUD_VM'])[0], dt.datetime.now(UTC)))


def look(keeper):
    """One look. What goes wrong is told once a day, not every half hour."""
    try:
        keeper.run()
    except Exception as e:
        why = f'{e.code} from {urllib.parse.urlsplit(e.url).netloc}: {e.read()[:500].decode(errors="replace")}' if isinstance(e, urllib.error.HTTPError) else f'{type(e).__name__}: {e}'
        keeper.say(why)
        keeper.tell(f'broken-{keeper.month}', "The nightly run's start and stop job has a problem",
                    'Nothing is started while this lasts. A machine that is on stops by itself 4 hours after its start.\n\n```\n' + why.replace('```', "'''") + '\n```', f'broken-{keeper.local:%Y-%m-%d}')


if __name__ == '__main__':
    main()
