#!/usr/bin/env python3
"""Exercise the v0.21 drive and inspection workflow on an isolated package copy."""
import argparse
import json
import math
from pathlib import Path
import shutil
import time

from maccad_mcp import DEFAULT_APP, DocSession, EXAMPLES, check_joint_rotation, decode_png, expect_error, temp_client

MODEL = EXAMPLES / '275 Nautilus Azimuth Thruster.maccad'


def check(client, source, folder, output):
    model = shutil.copytree(source, folder / source.name)
    design = json.loads((model / 'manifest.json').read_text())
    ids = {b['name']: b['id'] for b in design['bodies']}
    print(len(client.tool_names()), 'MCP tools')
    for layout, teeth, options in [('bevel', 24, {'spiralDegrees': 20}), ('worm', 12, {'wormStarts': -2}), ('differential', 20, {})]:
        pair = client.call('gear_drive', layout=layout, driverTeeth=teeth, wheelTeeth=32,
                           moduleMM=4, faceWidthMM=12, motorRPM=20, **options)
        assert pair['steps'] and (layout != 'worm' or pair['wheelTurnsPerInput'] == -1 / 16)
    with DocSession.open(client, model, compact=True) as s:
        assert not s.opened['rebuildIssues'] and s.opened['activeBodyCount'] == len(design['bodies']), str(s.opened)[:500]
        print(s.opened['activeBodyCount'], 'bodies,', s.opened['featureCount'], 'features')

        def chart(tool, filename, use_doc=False, **kwargs):
            response = (s.call_with_content(tool, revision=s.revision, image=True, **kwargs) if use_doc
                        else client.call_with_content(tool, image=True, **kwargs))
            data = decode_png(response)
            if output:
                (output / (filename + '.png')).write_bytes(data)
            return response['structuredContent']

        baseline = client.call('drive_engineering', action='analyze')['report']
        assert baseline['drive']['outputRPM'] == 125 and baseline['result']['remainingPreloadN'] == 0
        report = chart('drive_engineering', 'thrust', action='analyze',
                       inputs=dict(preloadN=1000, leftSpeedFraction=0), differential=True)['report']
        assert report['drive']['differential']['rightRPM'] == 250 and 262 < report['result']['remainingPreloadN'] < 263
        search = client.call('drive_engineering', action='optimize', limits={'minRemainingPreloadN': 100}, objective='mass',
                             grid=dict(bearings=['6208', '7208BW'], materials=['steel'], insideMM=[0, 14], preloadN=[250, 1000]))['search']
        assert (search['evaluated'], search['feasible'], search['frontier']) == (8, 4, 2)
        print('Drive', baseline['drive']['outputRPM'], 'rpm,', baseline['drive']['outputNm'], 'Nm. Retained preload',
              report['result']['remainingPreloadN'], 'N.', search['frontier'], 'Pareto candidates')
        hub = dict(body=ids['Hub race 3'])
        features = s.edit('precision', **hub)
        rim = next(x['id'] for x in features['rims'] if abs(x['diameterMM'] - 70) < 1e-4)
        probe = dict(**hub, rim=rim, toleranceMM=.10, offsetMM=[.036, .048])
        inspection = chart('precision', 'position', use_doc=True, **probe)
        assert abs(inspection['deviationMM'] - .12) < 1e-6 and inspection['marginMM'] < 0
        mmc = s.edit('precision', **probe, condition='hole', limitsMM=[70, 70.2], measuredDiameterMM=70.04)
        assert mmc['marginMM'] > 0
        cut = chart('cutter_access', 'access', use_doc=True, body=ids['Blade 1 · swept foil'], diameterMM=8, stickoutMM=40,
                    holderMM=24, samples=240, maximumTiltDegrees=28)
        assert 0 < cut['indexedCoverage'] < cut['tiltedCoverage'] <= 1 and cut['setups']
        print('Position', inspection['status'], mmc['status'], 'Blade coverage', cut['indexedCoverage'], cut['tiltedCoverage'])

        def pose(action, **options):
            return s.edit('compound_motion', action=action, **options)

        original = pose('inspect')
        assert len(original['joints']) == len(design['compoundMotion']['joints']) and pose('clear', preview=True)['configured']
        changed = original['joints']
        changed[0]['name'] = 'Preview'
        assert pose('save', joints=changed, preview=True)['preview'] and pose('inspect')['joints'][0]['name'] != 'Preview'

        def render(name):
            if output:
                file = folder / (name + '.png')
                s.call('export_image', subject='studio', resolution='hd', path=str(file))
                shutil.copy2(file, output)

        def recall(index):
            s.call('saved_view', action='recall', viewID=design['savedCameraViews'][index]['id'])

        recall(0)
        render('0')
        moved = pose('show', angleDegrees=24, steeringDegrees=26, pitchDegrees=-45, detail=True)
        assert moved['movingBodies'] == len(moved['transforms']) > 100
        transforms = {item['body']: item['transform'] for item in moved['transforms']}
        assert ids['Turntable'] in transforms and ids['Annulus'] not in transforms
        pitch = pose('show', angleDegrees=0, steeringDegrees=0, pitchDegrees=-45, detail=True)
        rotations = {item['body']: item['transform'] for item in pitch['transforms']}
        axes = {j['name']: j['axis'] for j in design['compoundMotion']['joints']}
        for blade in range(1, 6):
            turn = rotations[ids[f'Blade {blade} · swept foil']]['rotation']
            check_joint_rotation(turn, axes[f'Trunnion {blade}'], -45)
        assert math.isclose(rotations[ids['Pitch yoke']]['translation'][0], -.37 * 45)
        pose('show', angleDegrees=24, steeringDegrees=26, pitchDegrees=-45)
        render('steer')
        if output:
            assert (output / 'steer.png').read_bytes() != (output / '0.png').read_bytes()
        pose('play', rpm=12)
        time.sleep(.25)
        stopped = pose('pause')
        assert not stopped['playing'] and stopped['angleDegrees'] > 24 and not pose('close')['active']
        print('Motion', moved['movingBodies'], 'bodies. Paused at', stopped['angleDegrees'], 'degrees')
        if output:
            for i in range(1, len(design['savedCameraViews'])):
                recall(i)
                render(str(i))
        stale_rev = s.revision
        saved = pose('save', joints=changed, preview=False)
        assert saved['revision'] > stale_rev
        expect_error(lambda: s.call('compound_motion', revision=stale_rev, action='clear'),
                     'revision', message='Cleared the rig using a stale revision')
        s.reopen(compact=True)
        assert pose('inspect')['joints'] == changed and not pose('clear')['configured']
        assert (source / 'manifest.json').read_bytes() != (model / 'manifest.json').read_bytes()
        assert json.loads((source / 'manifest.json').read_text()) == design
        s.save()
        print('Joint edits, stale revision protection, save/reopen, clear and source integrity passed.')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, default=DEFAULT_APP / 'Contents/MacOS/MacCad')
    parser.add_argument('--model', type=Path, default=MODEL)
    parser.add_argument('--images', type=Path)
    args = parser.parse_args()
    if args.images:
        args.images.mkdir(parents=True, exist_ok=True)
    with temp_client(args.app, name="Nautilus bench", timeout=180) as (client, folder):
        check(client, args.model, folder, args.images)
