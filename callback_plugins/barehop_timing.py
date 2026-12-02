"""Safe timing-only callback: no task arguments, stdout, stderr or secrets."""
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import time

from ansible.plugins.callback import CallbackBase


class CallbackModule(CallbackBase):
    CALLBACK_VERSION = 2.0
    CALLBACK_TYPE = 'aggregate'
    CALLBACK_NAME = 'barehop_timing'
    CALLBACK_NEEDS_ENABLED = True

    def __init__(self):
        super().__init__()
        self.started = {}
        self.task_started = {}
        self.path = None
        self.run_start = time.monotonic()

    def _write(self, **fields):
        try:
            if self.path is None:
                return
            record = dict(timestamp=datetime.now(timezone.utc).isoformat(timespec='milliseconds'), **fields)
            with self.path.open('a', encoding='utf-8') as stream:
                stream.write(json.dumps(record, ensure_ascii=False) + '\n')
        except OSError as exc:
            self._display.warning('Barehop timing log write failed: %s' % exc)

    def v2_playbook_on_start(self, playbook):
        try:
            folder = Path(__file__).resolve().parent.parent / 'logs'
            folder.mkdir(mode=0o700, exist_ok=True)
            stamp = datetime.now(timezone.utc).strftime('%Y%m%dT%H%M%S.%fZ')
            self.path = folder / ('deploy-' + stamp + '.jsonl')
            fd = os.open(self.path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
            os.close(fd)
            self._display.display('Barehop timing log: ' + str(self.path))
            self._write(event='run_start')
        except OSError as exc:
            self.path = None
            self._display.warning('Cannot create Barehop timing log: %s' % exc)

    def v2_playbook_on_task_start(self, task, is_conditional):
        self.task_started[str(task._uuid)] = time.monotonic()
        self._write(event='task_start', task=task.get_name())

    def v2_runner_on_start(self, host, task):
        key = (host.get_name(), str(task._uuid))
        self.started[key] = time.monotonic()
        self._write(event='host_start', host=key[0], task=task.get_name())

    def _finish(self, result, status):
        host = result._host.get_name()
        task = result._task
        key = (host, str(task._uuid))
        start = self.started.pop(key, None)
        # Only read explicitly safe scalar metadata; never serialize result dictionaries.
        fields = dict(event='host_end', host=host, task=task.get_name(), status=status)
        if start is not None:
            fields['seconds'] = round(time.monotonic() - start, 3)
        if task.name == 'Run pinned installer (output hidden to protect generated secrets)':
            rc = result._result.get('rc')
            delta = result._result.get('delta')
            if isinstance(rc, int):
                fields['rc'] = rc
            if isinstance(delta, str) and all(c in '0123456789:.' for c in delta):
                fields['remote_elapsed'] = delta
        if task.name == 'Reboot when requested by upstream':
            elapsed = result._result.get('elapsed')
            if isinstance(elapsed, (int, float)):
                fields['remote_elapsed_seconds'] = elapsed
        self._write(**fields)

    def v2_runner_on_ok(self, result):
        self._finish(result, 'changed' if result._result.get('changed') else 'ok')

    def v2_runner_on_failed(self, result, ignore_errors=False):
        self._finish(result, 'failed')

    def v2_runner_on_unreachable(self, result):
        self._finish(result, 'unreachable')

    def v2_runner_on_skipped(self, result):
        self._finish(result, 'skipped')

    def v2_playbook_on_stats(self, stats):
        self._write(event='run_end', seconds=round(time.monotonic() - self.run_start, 3),
                    hosts={host: stats.summarize(host) for host in sorted(stats.processed)})
