"""Schema 5 checks: an app that does not know the settings stored inside a
plan's or workout's exercises cannot erase them. Runs against the named,
isolated loopback database only, with the same setup as test_api.py."""
import datetime
import unittest

import test_api
from test_api import OTHER, OWNER, PLAN, SPLIT, api, session_row, sql

BENCH = {'name': 'Bench Press', 'exerciseId': 'builtin:bench-press', 'sets': 1, 'note': None,
         'setTargets': [{'reps': 8, 'weight': 60, 'rpe': None}]}
WITH_SETTINGS = {**BENCH, 'setTargets': [{**BENCH['setTargets'][0], 'repsMin': 8, 'repsMax': 12}],
                 'prescription': '1 x 8-12', 'effort': 'RIR 2', 'rest': '2-3 min', 'supersetGroup': 'A',
                 'progression': {'model': 'double', 'increment': 2.5, 'backoffPercent': 10}, 'loadMode': 'added'}


def plan_row(exercise):
    """The whole row, edited just now: always the newest edit so far."""
    updated = datetime.datetime.now(datetime.timezone.utc).isoformat()
    return {'id': PLAN, 'user_id': OWNER, 'split_id': SPLIT, 'name': 'Push', 'updated_at': updated,
            'data': {'id': PLAN, 'splitId': SPLIT, 'name': 'Push', 'exercises': [exercise]}}


class NestedExerciseSettingsTest(unittest.TestCase):
    setUp = test_api.TrainingBlocksApiTest.setUp

    def activate(self, schema, owner=OWNER):
        self.assertEqual(api('rpc/activate_training_schema', 'POST', {}, owner=owner, schema=schema), (200, schema))

    def level(self, owner=OWNER):
        return sql(f"select minimum_training_schema from account_training_capabilities where user_id='{owner}'")

    def save(self, exercise, schema):
        return api('workout_plans', 'POST', plan_row(exercise), schema=schema)

    def stored(self):
        status, rows = api(f'workout_plans?id=eq.{PLAN}', schema=5)
        self.assertEqual(status, 200, rows)
        return rows[0]['data']['exercises'][0]

    def test_below_5_an_older_apps_save_erases_the_settings(self):
        """Why the gate exists: the exercise list is one key and is replaced whole."""
        self.activate(4)
        self.assertLess(self.save(WITH_SETTINGS, schema=5)[0], 300)
        self.assertEqual(self.stored(), WITH_SETTINGS)
        self.assertLess(self.save(BENCH, schema=4)[0], 300)
        self.assertEqual(self.stored(), BENCH)

    def test_at_5_older_apps_are_refused_and_the_settings_stay(self):
        self.activate(4)
        self.activate(5)
        self.activate(5)  # Idempotent.
        self.assertEqual(self.level(), '5')
        self.assertLess(self.save(WITH_SETTINGS, schema=5)[0], 300)
        for version in (1, 2, 3, 4):
            for status, body in (self.save(BENCH, schema=version),
                                 api(f'workout_plans?id=eq.{PLAN}', 'PATCH', plan_row(BENCH), schema=version),
                                 api('workout_sessions', 'POST', session_row(1), schema=version),
                                 api('workout_plans', schema=version),
                                 api('rpc/activate_training_schema', 'POST', {}, schema=version)):
                self.assertEqual((status, body['code']), (426, 'PT426'), (version, body))
        self.assertEqual(self.stored(), WITH_SETTINGS)
        self.assertLess(self.save(BENCH, schema=5)[0], 300)  # A current app can still clear them.
        self.assertEqual(self.stored(), BENCH)
        self.assertEqual(self.level(), '5')

    def test_installing_it_refuses_nobody_and_accounts_rise_one_by_one(self):
        self.activate(4)
        self.assertEqual(api('workout_plans', schema=4)[0], 200)
        self.activate(5)
        self.activate(4, owner=OTHER)
        self.assertEqual(api('workout_plans', owner=OTHER, schema=4)[0], 200)
        self.assertEqual((self.level(), self.level(OTHER)), ('5', '4'))

    def test_a_fresh_account_can_start_at_5_with_its_workspace_prepared(self):
        self.activate(5)
        self.assertEqual(sql(f"select count(*) from training_blocks where split_id='{SPLIT}'"), '1')
        self.assertEqual(sql(f"select count(*) from workout_progress where user_id='{OWNER}'"), '1')


if __name__ == '__main__':
    unittest.main(verbosity=2)
