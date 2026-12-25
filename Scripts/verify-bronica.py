#!/usr/bin/env python3
"""Verify the ETR study through native MCP. Only disposable copies are edited."""
import argparse
import json
from pathlib import Path

from bronica import CALIPER, ETR, MODEL, PARAMS, X, uid
from maccad_mcp import DEFAULT_APP, EXAMPLES, DocSession, check_joint_rotation, near, param, temp_client


def overlaps(doc, label):
    r = doc.edit('check_assembly', limit=10)
    print(label, r['bodyCount'], 'active,', r['scopePairCount'], 'pairs,', r['overlapCount'], 'overlaps')
    assert r['complete'] and r['passed'], ([(a['names'],a['volumeMM3']) for a in r['overlaps']], r['issues'])


def geometry(doc, ids, *names):
    bodies = {b['id']:b for b in doc.model()['document']['bodies']}
    return [(b['minimumMM'],b['maximumMM']) for b in (bodies[ids[n]] for n in names)]


def rear(client, tmp, m, ids):
    # Stop immediately before subtraction to measure the actual opening tool.
    cut = next(i for i,f in enumerate(m['features']) if f['name']=='Magazine register cut')
    features = m['features'][:cut]
    live = {o['bodyId'] for f in features for o in f['outputs']}
    prefix = dict(m,features=features,bodies=[b for b in m['bodies'] if b['id'] in live],
                  documentId=uid('Rear datum'))
    for key in ('compoundMotion','explodedView','configurations'):
        prefix.pop(key)
    path = tmp/'Rear datum.maccad'
    path.mkdir()
    (path/'manifest.json').write_text(json.dumps(prefix))
    with DocSession.open(client,path,compact=True) as doc:
        assert not doc.opened['rebuildIssues'], doc.opened['rebuildIssues'][:2]
        (lo,hi),(a,b) = geometry(doc,ids,'Magazine register','Film opening')
        for k,v in dict(face_width=hi[0]-lo[0],face_height=hi[2]-lo[2],gate_width=b[0]-a[0],
                        gate_height=b[2]-a[2],left_margin=hi[0]-b[0],top_margin=hi[2]-b[2]).items():
            near(v,CALIPER[k])
        assert a[1] < lo[1] < hi[1] < b[1]
        print('Rear face, aperture and both offsets verified')


def shade(doc, ids, depth):
    (_,rear),(seat,_),(lo,hi),(_,collar) = geometry(doc,ids,'Magazine register','Bayonet seat 1',
                                                    'Shade shell','Hood collar')
    near(rear[1]-seat[1],CALIPER['body_depth'])
    near(hi[0]-lo[0],CALIPER['shade_width'])
    near(hi[2]-lo[2],CALIPER['shade_height'])
    near(collar[1]-lo[1],depth)
    near(collar[1],-137.91)
    print('Hood depth',depth,'mm, front at',round(lo[1],3),'mm')


def pose(client, tmp, manifest, transforms, phase):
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
        overlaps(doc, f'{phase}°')


def verify(args):
    source = EXAMPLES/MODEL
    original = (source/'manifest.json').read_bytes()
    model = ETR().construct_etr()
    assert json.loads(original)==json.loads(json.dumps(model)), 'Regenerate '+MODEL
    ids = {b['name']:b['id'] for b in model['bodies']}
    with temp_client(args.app,name='Bronica',isolate_home=True,timeout=300) as (client,tmp):
        rear(client,tmp,model,ids)
        poses = {}
        with DocSession.open_copy(client,source,tmp) as doc:
            assert not doc.opened['rebuildIssues']
            overlaps(doc,'Portrait')
            for phase in (90,145,180,360):
                state = doc.edit('compound_motion',action='show',angleDegrees=phase,detail=True)
                moves = {r['body']:r['transform'] for r in state['transforms']}
                if phase!=360:
                    assert moves[ids['Eyepiece']]==moves[ids['Eye cushion']]
                if phase==180:
                    check_joint_rotation(moves[ids['Reflex carrier']]['rotation'],X,-45)
                    near(moves[ids['Magazine shell']]['translation'][1],64)
                if phase!=360:
                    poses[phase] = moves
            doc.edit('compound_motion',action='close')
            for label in ('Body','Finder','Bare finder','Open back','Magazine','Lens','Portrait','Field kit'):
                doc.run('preview_configuration',configurationID=uid('config '+label),timeout=240)
                doc.reopen(compact=True)
                assert not doc.opened['rebuildIssues'], doc.opened['rebuildIssues'][:2]
                if label in ('Finder','Bare finder'):
                    active = {b['id'] for b in doc.model()['document']['bodies']}
                    assert ids['Ocular'] in active
                    assert (ids['Eye cushion'] in active)==(label=='Finder')
                print('Reopened',label)
            overlaps(doc,'Field kit')
            shade(doc,ids,42.34)
            fit = doc.edit('scan_studio',action='fit',bodyID=ids['Throat mask'])['fit']
            print('Fit', {k:v for k,v in fit.items() if isinstance(v,(float,int))})
            assert fit["count"]==fit["contactCount"]==73 and fit["rmsMM"] < .005 and abs(fit["worstMM"]) < .014
            doc.edit('set_parameters',parameters=[param(k,v) for k,v in dict(PARAMS,shade_depth=47.34).items()])
            shade(doc,ids,47.34)
            changes = doc.edit('scan_studio',action='refresh',preview=True)['changesMM']
            assert changes==CALIPER, changes
            doc.edit('scan_studio',action='refresh',preview=False)
            shade(doc,ids,42.34)
            doc.save()
        if args.poses:
            for phase,moves in poses.items():
                pose(client,tmp,model,moves,phase)
    assert (source/'manifest.json').read_bytes()==original


if __name__=='__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app',nargs='?',default=DEFAULT_APP)
    parser.add_argument('--poses',action='store_true')
    verify(parser.parse_args())
