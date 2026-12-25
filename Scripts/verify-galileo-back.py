#!/usr/bin/env python3
"""MOD-131, MOD-134. Check Galileo's two views, adapter, focus stack and folding shade on copies."""
import argparse
import json
from math import dist, pi
from pathlib import Path

from galileo import Galileo, MODEL, SECTION, TARGET, X, Y, add_references, plate_image, section_image, uid
from maccad_mcp import (DEFAULT_APP, EXAMPLES, PDF_SIGNATURE, PNG_SIGNATURE, DocSession,
                        check_joint_rotation, check_poses, check_solids, near, param, temp_client)


def render(doc, folder, name, recall=True):
    if folder:
        folder.mkdir(parents=True, exist_ok=True)
        if recall:
            doc.call('saved_view', action='recall', viewID=uid('view '+name))
        path = folder / ('359-'+name.lower().replace(' ', '-')+'.png')
        doc.call('export_image', subject='studio', resolution='hd', path=str(path), overwrite=True)
        print('Rendered', path.name)


def drawings(doc, folder, plate):
    folder.mkdir(parents=True, exist_ok=True)
    for label in ('assembly', 'plate', 'service'):
        path = folder / f'359-{label}.pdf'
        options = dict(path=str(path), overwrite=True)
        if label == 'assembly':
            report = doc.edit('assembly_drawing', action='export', **options)
            assert not report['issues'], report['issues']
            print(report['sheets'], 'sheets', report['quality'])
        elif label == 'plate':
            doc.edit('shop_drawing', action='export', body=plate, **options)
        else:
            doc.edit('export_exploded_pdf', style='presentation', **options)
        assert path.read_bytes().startswith(b'%PDF-')
        print('Exported', path.name)


def proofs(doc, plate, args):
    options = dict(referenceID=uid('Plate silhouette'), bodyIDs=[plate], resolution=1200)
    revision = doc.revision
    preview = doc.edit('photo_trace', action='create', referenceID=options['referenceID'],
                       mode='plate', indices=list(range(6)), depthMM=2.5, clearanceMM=0)
    assert preview['preview'] and len(preview['featureNames']) == 2 and doc.revision == revision
    for folder, action, name, magic in [(args.renders, 'overlay', '359-overlay.png', PNG_SIGNATURE),
                                        (args.drawings, 'template', '359-template.pdf', PDF_SIGNATURE)]:
        if folder:
            folder.mkdir(parents=True, exist_ok=True)
            path = folder / name
            report = doc.edit('photo_trace', action=action, path=str(path), overwrite=True, **options)
            assert path.read_bytes().startswith(magic)
            assert report['comparison']['overlapFraction'] > .99
            print('Exported', name, report['comparison'])


def register(doc):
    """Pick the inner walls of the two upper holes in both saved images."""
    tool = 'photo_reference'
    xy, xz = uid('Plate silhouette'), uid('Plate section')
    pairs = [(220,100), (220,75), (980,75), (980,100)]
    points = [[-38,30,0], [-38,30,2.5], [38,30,2.5], [38,30,0]]
    projected = doc.call(tool, action='map', referenceID=xz, points=pairs)['worldMM']
    stations = []
    for i, (u,v) in enumerate(pairs):
        near(dist(projected[i], points[i]), 0)
        samples = [dict(referenceID=xy, pixel=[u,180]), dict(referenceID=xz, pixel=[u,v])]
        fit = doc.call(tool, action='landmark', samples=samples)['landmark']
        near(dist(fit['point'], points[i]), 0)
        near(fit['maxErrorMM'], 0)
        stations.append(samples)
    revision = doc.revision
    preview = doc.edit(tool, action='wire', stations=stations)
    assert preview['preview'] and doc.revision == revision
    built = doc.edit(tool, action='wire', stations=stations, preview=False)
    path, = [f for f in doc.manifest()['features'] if f['id'] == built['featureID']]
    actual = path['parameters']['path']['_0']['stations']
    for station, expected in zip(actual, points, strict=True):
        near(dist(station['point'], expected), 0)
    doc.undo()
    assert all(f['id'] != built['featureID'] for f in doc.manifest()['features'])
    print('Four paired picks reconstructed a 76 mm bridge with 2.5 mm sides. Wire undone.')


def folds(doc, ids, folder):
    doc.call('saved_view', action='recall', viewID=uid('view Fold'))
    poses = {}
    for phase, side, face in [(36,45,0),(72,90,0),(123.5,90,45),(180,90,90),
                              (236.5,90,45),(324,45,0),(360,0,0)]:
        state = doc.edit('compound_motion', action='show', angleDegrees=phase, detail=True)
        pose = {row['body']:row['transform'] for row in state['transforms']}
        for name,axis,angle in [('West',Y,side),('East',Y,-side),('North',X,face),('South',X,-face)]:
            check_joint_rotation(pose[ids[name+' flag']]['rotation'], axis, angle)
        if phase <= 180:
            poses[phase] = pose
        if phase == 180:
            render(doc, folder, 'Fold', recall=False)
    doc.edit('compound_motion', action='close')
    return poses


def edits(doc, ids):
    def check_stack(lift, thickness):
        bodies = {b['id']:b for b in doc.model()['document']['bodies']}
        for name,low,high in [('Adapter plate',2.5-thickness,2.5),('Carrier housing',3.2,10.8),
                              ('Depth spacer',3.2,3.2+lift),('Ground glass',4.5+lift,6.1+lift),
                              ('Screen retainer',6.1+lift,7.4+lift)]:
            near(bodies[ids[name]]['minimumMM'][2], low)
            near(bodies[ids[name]]['maximumMM'][2], high)
        # Confirm the gate and all four through holes survive a change to stock thickness.
        # The two rounded profiles use 15 chords per quarter, within 0.4 mm² of ideal.
        area = (96*76 - (4-pi)*8**2) - (56*44 - (4-pi)*2**2) - 4*pi*2**2
        near(bodies[ids['Adapter plate']]['volumeMM3']/thickness, area, tolerance=.4)
    check_stack(1,2.5)
    doc.edit('set_parameters', parameters=[param('screen_lift',1.8),param('plate_thickness',3)])
    check_stack(1.8,3)
    assert check_solids(doc, 'Adjusted focus')
    doc.undo()
    check_stack(1,2.5)


def verify(args):
    source = args.model / 'manifest.json'
    original = source.read_bytes()
    model = json.loads(original)
    expected = Galileo().construct()
    image = plate_image()
    section = section_image()
    assert image == (EXAMPLES/'references'/TARGET).read_bytes()
    assert section == (EXAMPLES/'references'/SECTION).read_bytes()
    add_references(expected, image, section)
    assert model == json.loads(json.dumps(expected)), 'Regenerate '+MODEL
    ids = {b['name']:b['id'] for b in model['bodies']}
    with temp_client(args.app, name='Galileo', isolate_home=True, timeout=300) as (client,tmp):
        with DocSession.open_copy(client,args.model,tmp) as doc:
            proofs(doc, ids['Adapter plate'], args)
            assert check_solids(doc, 'Deployed')
            poses = folds(doc, ids, args.renders)
            for name in ('Ground glass','Service','Datum','Pivot','Galileo'):
                render(doc, args.renders, name)
            if args.drawings:
                drawings(doc, args.drawings, ids['Adapter plate'])
            edits(doc, ids)
            doc.reopen(compact=True)
            assert not doc.opened['rebuildIssues']
            register(doc)
            doc.save()
            readings = doc.call('photo_reference', action='status')['resolved']
            assert {reading['source'] for reading in readings} == {'photo', 'known'}
            for reading in readings:
                near(reading['valueMM'], 80)
                assert not reading['conflict']
        if args.poses:
            check_poses(client,tmp,model,poses)
    assert source.read_bytes() == original


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', nargs='?', default=DEFAULT_APP)
    parser.add_argument('--model', type=Path, default=EXAMPLES/MODEL)
    parser.add_argument('--renders', type=lambda p: Path(p).resolve())
    parser.add_argument('--drawings', type=lambda p: Path(p).resolve())
    parser.add_argument('--poses', action='store_true', help='Check four discrete moving positions as solids')
    verify(parser.parse_args())
