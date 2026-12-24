#!/usr/bin/env python3
"""MOD-123–128. Exercise Falco Pro II engineering review and native gallery exports on copies."""
import argparse
from collections import Counter
import json
from pathlib import Path

import nautilus
from falco_pro_ii import MODEL, PARAMS, Airframe
from maccad_mcp import (DEFAULT_APP, EXAMPLES, DocSession, check_poses, check_solids,
                        decode_png, near, param, temp_client)


def render(doc, target, name, label, recall=True):
    if target:
        target.mkdir(parents=True, exist_ok=True)
        if recall:
            doc.call('saved_view', action='recall', viewID=nautilus.uid('view '+name))
        path = target / f'357-{label}.png'
        doc.call('export_image', subject='studio', resolution='hd', path=str(path), overwrite=True)
        print('Rendered', path.name)


def sheets(doc, ids, folder):
    folder.mkdir(parents=True, exist_ok=True)
    for part, label in [('FP8 pin','pin'), ('sleeve','sleeve'), ('carrier','carrier'),
                        ('FS8 spacer 1','spacer'), ('assembly','assembly'), ('service','service')]:
        path = folder / f'357-{label}.pdf'
        options = dict(path=str(path), overwrite=True)
        if part == 'assembly':
            report = doc.edit('assembly_drawing', action='export', **options)
            assert not report['issues'], report['issues']
            print(report['sheets'], 'sheets', report['quality'])
        elif part == 'service':
            doc.edit('export_exploded_pdf', style='presentation', **options)
        else:
            doc.edit('shop_drawing', action='export', body=ids['Port fore '+part], **options)
        assert path.read_bytes().startswith(b'%PDF-')
        print('Exported', path.name)


def motion(doc, renders):
    def control(action, **kw):
        return doc.edit('compound_motion', action=action, **kw)

    def survey(**kw):
        return control('checkRotors', clearanceMM=2, **kw)['rotorCheck']

    check = survey(endSteeringDegrees=90)
    sweep = check['sweep']
    assert check['current']['clear'] and len(check['current']['pairs']) == 6
    assert sweep['status'] == 'limit' and sweep['intervalDegrees'] <= .001
    limit = sweep['clearThroughDegrees']
    assert survey(endSteeringDegrees=limit)['sweep']['status'] == 'clear'
    assert not survey(steeringDegrees=sweep['limitingPose']['steerDegrees'])['current']['clear']
    print('Spinning envelopes at 2 mm clear through', limit, 'degrees of steering')
    for steer in range(0,91,5):
        result = control('checkRotors', steeringDegrees=steer, angleDegrees=0, checkSolids=True)['parked']
        assert result['passed'] and result['complete'], (steer, result)
    wrong = control('checkRotors', steeringDegrees=90, angleDegrees=56, checkSolids=True)['parked']
    assert wrong['complete'] and wrong['overlapCount'] > 0, wrong
    print('Parked rotors clear every 5° through 90°. Misindexed 56° drive produces',
          wrong['overlapCount'], 'overlaps.')
    poses = {}
    if renders:
        doc.call('saved_view', action='recall', viewID=nautilus.uid('view Transit'))
    for steer, angle, pitch in [*((i,0,0) for i in range(15,91,15)), (0,42,-8), (0,135,8)]:
        state = control('show', steeringDegrees=steer, angleDegrees=angle, pitchDegrees=pitch, detail=True)
        label = f'fold-{steer}' if steer else f'spin-{angle}'
        poses[label] = {row['body']: row['transform'] for row in state['transforms']}
        if steer == 90:
            render(doc, renders, 'Transit', 'transit', recall=False)
    control('close')
    return poses


def service(doc, model):
    groups = {g['name']:g['bodyIds'] for g in model['explodedView']['groups']}
    target = groups['Battery cartridge']
    latch = groups['Pack latch']
    def plan(*moves):
        return doc.edit('plan_removal', bodyIDs=target, serviceSteps=[*moves, dict(direction='+y')])
    blocked = plan()
    assert not blocked['passed'] and blocked['stoppedAtStep'] == 1
    assert any(o['name']=='Latch bar' and o['status']=='blocked' for o in blocked['obstacles'])
    hit = blocked['firstHit']
    assert hit['localized'] and hit['clearThroughMM'] <= 1.7 <= hit['hitByMM']
    route = plan(dict(bodyIDs=latch, direction='+z'))
    assert route['passed'] and [m['direction'] for m in route['installation']] == ['-y','-z']
    print('Latch then battery', [(m['direction'], m['distanceMM']) for m in route['steps']])


def full_spin(client, tmp):
    """Bound each independently driven shaft for all angles while fully deployed.

    Four coaxial, rotation-invariant volumes enclose one moving group. Check
    their union covers every rotor solid by comparing native common volumes
    with each part's volume. Each envelope must miss all other solids, even
    the envelopes on the other three motors. No angular sampling is used.
    """
    frame = Airframe()
    model = frame.construct()
    frame.section('Root')
    envelopes = []
    for joint in frame.joints:
        if not joint['name'].endswith(' rotor'):
            continue
        assert joint['axis'] == nautilus.Z
        ids = []
        # Axial limits are offsets above the pivot, followed by outside and
        # inside radii. Adjacent axial bands meet without positive overlap.
        for low, high, radius, bore in [(6.05,22.45,3.01,0), (11.95,22.45,18.1,15.55),
                                        (22.45,32,18.1,0), (32,50,106,0)]:
            index = frame.ring(joint['name']+' envelope',low,high,radius,nautilus.steel,bore,
                               base=joint['pivot'])
            ids.append(frame.bodies[index]['id'])
        envelopes.append((joint, ids))
    assert len(envelopes) == 4
    package = tmp/'Envelope.maccad'
    package.mkdir()
    (package/'manifest.json').write_text(json.dumps(model))
    with DocSession.open(client, package, compact=True) as doc:
        for config in [None, *model['configurations']]:
            if config:
                doc.run('preview_configuration',configurationID=config['id'])
                doc.reopen(compact=True)
            assert not doc.opened['rebuildIssues']
            volumes = {b['id']: b['volumeMM3'] for b in doc.model()['document']['bodies']}
            errors = []
            for joint, ids in envelopes:
                result = doc.edit('check_assembly', bodyIDs=ids, limit=100)
                assert result['complete'] and result['overlapCount'] == len(result['overlaps'])
                covered = Counter()
                for hit in result['overlaps']:
                    other, = set(hit['inspection']['bodyIDs']).difference(ids)
                    covered[other] += hit['volumeMM3']
                assert set(covered) == set(joint['bodies']), joint['name']
                errors.extend(abs(volume-volumes[body]) for body, volume in covered.items())
            print(config['name'] if config else 'Stock', len(errors), 'moving solids, maximum volume error', max(errors))
            assert max(errors) < 1e-6


def engineering(doc, ids):
    fits = [dict(pin=ids[k+' FP8 pin'], sleeve=ids[k+' sleeve'], pinToleranceMM=.01,
                 boreToleranceMM=.01, minimumEngagementMM=11, maximumPlayMM=.06, positionMM=.01)
            for k in ('Port fore','Port aft','Starboard fore','Starboard aft')]
    for bore, clearance in [(8.06,.01),(8.02,-.01)]:
        result = doc.edit('manufacturing_checks', action='review', process='cnc', fitOnly=True,
                          fits=fits, variation=[dict(name='sleeve_bore', value=bore)])
        assert len(result['fits']) == 4 and result['acceptable'] == (clearance > 0)
        for fit in result['fits']:
            near(fit['minimumRadialMM'], clearance)
            near(fit['engagementMM'], 11.9)
    print('All four hinge fits pass at 8.06 mm and predict binding at 8.02 mm.')
    for key, value, count in [('pack_width',40,2), ('sleeve_bore',7.96,4)]:
        doc.edit('set_parameters', parameters=[param(k,v) for k,v in {**PARAMS,key:value}.items()])
        hits = doc.edit('check_assembly', limit=10)
        assert hits['complete'] and hits['overlapCount']==count
        if key == 'pack_width':
            assert {n for pair in hits['overlaps'] for n in pair['names']} == {
                'Battery case','Battery rail','Battery rail · 2'}
            for pair in hits['overlaps']:
                near(pair['volumeMM3'], 345.6)
        else:
            assert {frozenset(h['inspection']['bodyIDs']) for h in hits['overlaps']} == {
                frozenset((f['pin'],f['sleeve'])) for f in fits}
        print(key, value, [round(h['volumeMM3'],3) for h in hits['overlaps']])
        doc.undo()
        assert check_solids(doc,'Undo '+key)


def verify(args):
    source = EXAMPLES / MODEL
    manifest = source / 'manifest.json'
    original = manifest.read_bytes()
    model = json.loads(original)
    assert model == json.loads(json.dumps(Airframe().construct())), 'Regenerate '+MODEL
    ids = {b['name']:b['id'] for b in model['bodies']}
    with temp_client(args.app, name='Falco Pro II', isolate_home=True) as (client,tmp):
        decode_png(client.call_with_content('examples',action='read',example=357,image=True), strict=True)
        full_spin(client, tmp)
        with DocSession.open_copy(client,source,tmp) as doc:
            assert check_solids(doc,'Deployed')
            revision = doc.revision
            screws = sum(row['quantity'] for row in doc.call('procurement')['rows']
                         if row.get('part',{}).get('code')=='SHCS-M4' and row['part']['source']=='buy')
            assert screws == 16
            service(doc, model)
            poses = motion(doc, args.renders)
            for name, label in [('Falco Pro II','falco-pro-ii'),('Trunnion','trunnion'),
                                ('Battery bay','battery'),('Powertrain','powertrain'),('Service','service')]:
                render(doc,args.renders,name,label)
            if args.drawings:
                sheets(doc,ids,args.drawings)
            assert doc.revision == revision
            engineering(doc, ids)
            for config in model['configurations']:
                doc.run('preview_configuration',configurationID=config['id'])
                doc.reopen(compact=True)
                assert check_solids(doc, config['name'])
                radius = {'Glacier':98,'Circuit':86}[config['name']]
                current = doc.edit('compound_motion',action='checkRotors')['rotorCheck']['current']
                assert current['clear'] and all(radius < d['radiusMM'] < radius+1 for d in current['discs'])
        if args.poses:
            check_poses(client,tmp,model,poses)
    assert original == manifest.read_bytes()


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', nargs='?', default=DEFAULT_APP)
    parser.add_argument('--renders', type=lambda p: Path(p).resolve())
    parser.add_argument('--drawings', type=lambda p: Path(p).resolve())
    parser.add_argument('--poses', action='store_true', help='Rebuild eight discrete positions for full solid checks')
    verify(parser.parse_args())
