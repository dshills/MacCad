#!/usr/bin/env python3
"""Check the mating geometry of Forma on disposable documents via native MCP."""
import argparse
from math import pi
import json
from pathlib import Path

from forma import CASE, MODEL, PARAMS, SEAT, X, Forma, uid
from maccad_mcp import (DEFAULT_APP, EXAMPLES, DocSession, check_joint_rotation,
                        near, param, temp_client)


def overlaps(doc, members, label):
    """Check every pair involving a selected part, including against Argento."""
    report = doc.edit('check_assembly', bodyIDs=members, limit=10)
    print(label, report['bodyCount'], 'active,', report['scopePairCount'], 'pairs,',
          report['solidProbes'], 'probes,', report['overlapCount'], 'overlaps')
    assert report['passed'] and report['complete'], (report['overlaps'], report['issues'])


def dimensions(doc, ids, thickness, offset, lift=0):
    bodies = {b['id']:b for b in doc.model()['document']['bodies']}
    shoe = bodies[ids['Dock shoe']]
    near(shoe['minimumMM'][2], -8-thickness)
    near(shoe['maximumMM'][2], -8)
    for axis, size in enumerate((60,38)):
        near(shoe['minimumMM'][axis], -size/2)
        near(shoe['maximumMM'][axis], size/2)
    # 15 chords per quarter circle gives < 0.1 mm² deviation at R4.
    near(shoe['volumeMM3']/thickness, 60*38 - (4-pi)*4**2 - 4*pi*2**2, tolerance=.1)
    near(bodies[ids['Grip dovetail']]['minimumMM'][0], 95+offset-27)
    near(bodies[ids['Extension tube']]['maximumMM'][0], 95+offset-27)
    near(bodies[ids['Grip bedding plate']]['minimumMM'][0],109+offset-27)
    near(bodies[ids['Clamp spindle']]['maximumMM'][0],109+offset-27)
    near(bodies[ids['Rosette shoulder']]['minimumMM'][0], 86)
    near(bodies[ids['Neck']]['minimumMM'][2], 108.5)
    near(bodies[ids['Neck']]['maximumMM'][2], 136+lift)
    near(bodies[ids['Handle spine']]['minimumMM'][2], 136+lift)
    near(bodies[ids['Handle spine']]['maximumMM'][2], 154+lift)


def case_alignment(doc, ids, closed):
    bodies = {b['id']:b for b in doc.model()['document']['bodies']}
    tray, lid = [bodies[ids[n+' seal']] for n in ('Field tray','Lid')]
    for axis in (0,2):
        for edge in ('minimumMM','maximumMM'):
            near(lid[edge][axis],tray[edge][axis]+(410 if axis==0 and not closed else 0))
    if closed:
        near(lid['maximumMM'][1],tray['minimumMM'][1])
        feet = [bodies[ids[f'{half} foot {sign}']]['minimumMM'][2]
                for half in ('Lid','Field tray') for sign in (-1,1)]
        for z in feet:
            near(z,-61)
        assert min(b['minimumMM'][2] for b in bodies.values()) >= -61.001
        pad = max(bodies[bid]['maximumMM'][1] for name,bid in ids.items()
                  if name.startswith('Lid cushion '))
        gap = bodies[ids['Hood lip']]['minimumMM'][1] - pad
        near(gap,6.1)
        print('Seals seated. Hood lip to cushion envelope',round(gap,2),'mm')


def pose(client, tmp, manifest, transforms, members, phase):
    # Freeze the returned MCP world transforms. check_assembly normally evaluates
    # the authored solids, independent of the current compound motion preview.
    sources = {o['bodyId']:f for f in manifest['features'] for o in f['outputs']}
    features = list(manifest['features'])
    for bid, transform in transforms.items():
        if not any(abs(x)>1e-9 for x in transform['rotation']+transform['translation']):
            continue
        source = sources[bid]
        features.append(dict(id=uid(f'{phase} '+bid), enabled=True, name='Pose '+str(phase),
            componentId=source['componentId'], type='transform', parameters=transform,
            inputs=[dict(kind='body',role='target',bodyId=bid,featureId=source['id'])],
            outputs=[dict(bodyId=bid,disposition='update',provenanceKey='target/'+bid)]))
    model = dict(manifest, features=features, documentId=uid('Pose '+str(phase)))
    model.pop('compoundMotion')
    target = tmp / f'Pose {phase}.maccad'
    target.mkdir()
    (target/'manifest.json').write_text(json.dumps(model))
    with DocSession.open(client,target,compact=True) as doc:
        assert not doc.opened['rebuildIssues'], doc.opened['rebuildIssues'][:3]
        overlaps(doc, members, f'{phase}°')


def verify(args):
    def render(name):
        if args.renders:
            args.renders.mkdir(exist_ok=True,parents=True)
            doc.call('saved_view',action='recall',viewID=uid('view '+name))
            path = args.renders / ('360-'+name.lower().replace(' ','-')+'.png')
            doc.call('export_image',subject='studio',resolution='hd',path=str(path),overwrite=True)
            print('Rendered',path.name)

    rig = Forma()
    manifest = rig.construct()
    source = args.model / 'manifest.json'
    original = source.read_bytes()
    assert json.loads(original)==json.loads(json.dumps(manifest)), 'Regenerate '+MODEL
    ids = {b['name']:b['id'] for b in rig.bodies}
    case = rig.groups[CASE]
    kit = [b['id'] for b in rig.bodies[rig.camera_count:] if b['id'] not in rig.consumed and b['id'] not in case]
    with temp_client(args.app, name='Forma',isolate_home=True,timeout=300) as (client,tmp):
        with DocSession.open_copy(client,args.model,tmp) as doc:
            assert not doc.opened['rebuildIssues'], doc.opened['rebuildIssues'][:3]
            doc.edit("scan_studio",action="load",path=str(EXAMPLES/"references/360-shoe.obj"),preview=False)
            fit = doc.edit("scan_studio",action="fit",bodyID=ids["Dock shoe"])["fit"]
            assert fit["contactCount"] == fit["count"] == 264 and fit["intrusionCount"] == 0, fit
            print("Measured shoe against the assembly",fit["count"],"contacts, RMS",fit["rmsMM"],"mm")
            doc.undo()
            assert "scan" not in doc.call("scan_studio",action="status")
            print(len(kit),'accessories and',len(case),'case parts')
            overlaps(doc,kit,'Ready')
            for name in ('Forma','Dock','Walnut','Carry','Monitor','Service'):
                render(name)
            dimensions(doc,ids,6,27)
            changed = dict(PARAMS,grip_offset=35,shoe_thickness=8,handle_lift=12)
            doc.edit('set_parameters',parameters=[param(k,v) for k,v in changed.items()]+[param(SEAT,0,'number')])
            dimensions(doc,ids,8,35,12)
            overlaps(doc,kit,'Wide grip')
            doc.undo()
            dimensions(doc,ids,6,27)
            doc.call('saved_view',action='recall',viewID=uid('view Forma'))
            poses = {}
            for phase in (45,180,360):
                state = doc.edit('compound_motion', action='show',angleDegrees=phase,detail=True)
                moves = {row['body']:row['transform'] for row in state['transforms']}
                if phase != 360:
                    poses[phase] = moves
                    check_joint_rotation(moves[ids['Tilt stem']]['rotation'],X,-11 if phase==45 else -22)
                if phase==180:
                    near(moves[ids['Battery hatch']]['translation'][0],-32)
            doc.edit('compound_motion',action='close')
            for label in ('Packed','Closed','Ready'):
                doc.run('preview_configuration',configurationID=uid('config '+label),timeout=240)
                doc.reopen(compact=True)
                assert not doc.opened['rebuildIssues'], doc.opened['rebuildIssues'][:3]
                if label!='Ready':
                    case_alignment(doc,ids,label=='Closed')
                    overlaps(doc,case,label)
                    render('In transit' if label=='Packed' else 'Closed')
                else:
                    overlaps(doc,kit,label)
        if args.poses:
            for phase,moves in poses.items():
                pose(client,tmp,manifest,moves,kit,phase)
    assert source.read_bytes()==original


if __name__=='__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app',nargs='?',default=DEFAULT_APP)
    parser.add_argument('--model',type=Path,default=EXAMPLES/MODEL)
    parser.add_argument('--renders',type=lambda p: Path(p).resolve())
    parser.add_argument('--poses',action='store_true')
    verify(parser.parse_args())
