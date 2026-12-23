#!/usr/bin/env python3
"""MOD-120–122. Exercise Banco's saved sizes and motion in a private MacCad host."""
import argparse
import csv
import json
from collections import Counter
from pathlib import Path

from banco import Banco, MODEL, uid
from maccad_mcp import DEFAULT_APP, DocSession, EXAMPLES, decode_png, near, temp_client


def catalog(client):
    codes=set()
    while True:
        page=client.call('standard_parts',offset=len(codes),limit=100)
        old=len(codes)
        codes.update(q['code'] for q in page['items'])
        assert len(codes)>old
        if len(codes)==page['total']:
            return codes


def stock(doc,codes,label,width,trays):
    report=doc.call('procurement')
    assert report['complete'] and not report['unassignedQuantity'], report['incompleteReasons']
    quantities=Counter()
    cuts=Counter()
    for row in report['rows']:
        code=row['part']['code']
        quantities[code]+=row['quantity']
        if row['part']['source']=='cut':
            cuts[code,round(row['lengthMM'],3)]+=row['quantity']
    total=sum(quantities.values())
    standard=sum(n for code,n in quantities.items() if code in codes)
    print(f'{label} · {standard}/{total} units in Part Library ({standard/total:.1%})')
    assert standard/total>=.80
    assert quantities['SLIDE450']==2*trays and quantities['PULL128']==trays+1
    assert quantities['CAST100']==quantities['FOOT40']==4
    assert quantities['SHCS-M8']==quantities['WASHER-M8']==16
    assert cuts['T40',width-80]==6 and cuts['FACE-16',width-446]==trays
    assert cuts['MAPLE-40',width]==14
    assert len([q for r in report['rows'] for q in r['memberIDs']])==doc.opened['activeBodyCount']
    return report['rows']


def publish_sheets(doc,rows,folder):
    folder.mkdir(parents=True,exist_ok=True)
    for scope in ('buy','cut','make'):
        target=folder/f'356-banco-{scope}.csv'
        doc.edit('export_procurement_csv',path=str(target),scope=scope,overwrite=True)
        with target.open(newline='') as f:
            actual=list(csv.DictReader(f))
        expected=[q for q in rows if q['part']['source']==scope]
        assert len(expected)==len(actual)
        for source,saved in zip(expected,actual):
            assert source['part']['code']==saved['code'] and source['quantity']==int(saved['quantity'])
            if scope=='cut':
                near(source['lengthMM']*source['quantity'],float(saved['total_length_mm']))
        print(scope,sum(q['quantity'] for q in expected),'units')
    target=folder/'356-banco.pdf'
    assembly=doc.edit('assembly_drawing',action='export',path=str(target),overwrite=True)
    assert not assembly['issues'] and assembly['sheets']>2
    assert target.read_bytes().startswith(b'%PDF-')
    print('Exported',target.name,assembly['sheets'],'sheets')
    target=folder/'356-banco-presentation.pdf'
    doc.edit('export_exploded_pdf',style='presentation',path=str(target),overwrite=True)
    assert target.read_bytes().startswith(b'%PDF-')
    print('Exported',target.name)


def motion(doc,model,renders):
    views={v['name']:v['id'] for v in model['savedCameraViews']}
    names={b['name']:b['id'] for b in model['bodies']}
    def render(label):
        if renders:
            doc.call('export_image',subject='studio',resolution='hd',overwrite=True,
                     path=str(renders/f'356-banco{label}.png'))
    if renders:
        renders.mkdir(parents=True,exist_ok=True)
        for name in ('Service','Hardware','Wall','Banco'):
            doc.call('saved_view',action='recall',viewID=views[name])
            render('' if name=='Banco' else '-'+name.lower())
            print('Rendered',name)
    poses={}
    for angle in (18,110,187,218,257,292,314,360):
        report=doc.edit('compound_motion',action='show',angleDegrees=angle,detail=True)
        pose={r['body']:r['transform'] for r in report['transforms']}
        if angle==360:
            assert all(abs(x)<1e-6 for m in pose.values() for x in m['rotation']+m['translation'])
        else:
            poses[angle]=pose
        if angle==110:
            near(pose[names['Drawer fascia']]['translation'][1],-300)
            near(pose[names['Interposer']]['translation'][1],-150)
            near(pose[names['Non-slip pad']]['translation'][2],-20)
            render('-motion')
    doc.edit('compound_motion',action='close')
    return poses


def check_solids(doc, label):
    assert not doc.opened["rebuildIssues"], str(doc.opened["rebuildIssues"])[:240]
    report=doc.edit("check_assembly",limit=10)
    print(label,report['scopePairCount'],'pairs',report['solidProbes'],'probes',report['overlapCount'],'overlaps',report['complete'])
    if report["overlaps"]:
        print([(row['names'],round(row['volumeMM3'],3)) for row in report["overlaps"]])
    return report['complete'] and report['passed']


def check_poses(client,tmp,model,poses):
    """Apply native motion matrices as rigid features in disposable geometry.

    check_assembly normally operates on the authored solids, even with a
    motion displayed. These discrete samples are not a continuous sweep.
    """
    source={out["bodyId"]:f for f in model["features"] for out in f["outputs"]}
    good=True
    for angle,transforms in poses.items():
        features=model["features"].copy()
        for bid,matrix in transforms.items():
            if not any(abs(x)>1e-8 for x in matrix["rotation"]+matrix["translation"]):
                continue
            original=source[bid]
            features.append(dict(id=uid(f'pose{angle}{bid}'), enabled=True, name="Pose "+str(angle),
                                 componentId=original['componentId'],type='transform',parameters=matrix,
                                 inputs=[dict(kind='body',role='target',bodyId=bid,featureId=original['id'])],
                                 outputs=[dict(bodyId=bid,disposition='update',provenanceKey='target/'+bid)]))
        package=dict(model,features=features,documentId=uid(f'pose{angle}'))
        package.pop('compoundMotion')
        target=tmp/f"{angle}.maccad"
        target.mkdir()
        (target/'manifest.json').write_text(json.dumps(package))
        with DocSession.open(client,target,compact=True) as pose:
            good &= check_solids(pose, f'Pose {angle}°')
    assert good


def price_casters(doc, rows):
    caster, = [r for r in rows if r["part"]["code"] == "CAST100"]
    priced = doc.edit("set_procurement", firstMember=caster["memberIDs"][0],
                      procurement=dict(caster["part"], unitPrice=35.25))
    near(priced["pricedSubtotalUSD"], 141)
    assert priced["unpricedPurchases"] == 424
    doc.undo()
    original = doc.call("procurement")
    assert original["rows"] == rows
    print("Four CAST100 casters priced at $141.00 total, then restored by undo.")


def verify(args):
    source=EXAMPLES/MODEL
    path=source/'manifest.json'
    original=path.read_bytes()
    model=json.loads(original)
    assert model==json.loads(json.dumps(Banco().construct())), 'Regenerate Banco'
    with temp_client(args.executable,name='Banco',isolate_home=True) as (client,tmp):
        decode_png(client.call_with_content("examples", action="read", example=356, image=True), strict=True)
        codes=catalog(client)
        with DocSession.open_copy(client,source,tmp) as doc:
            assert check_solids(doc,'Workshop')
            rows=stock(doc,codes,'Workshop',1200,5)
            price_casters(doc, rows)
            poses=motion(doc,model,args.renders)
            if args.drawings:
                publish_sheets(doc,rows,args.drawings)
            for name,width,trays in [('Garage',950,6),('Long bench',1500,5),('Workshop',1200,5)]:
                config=next(x for x in model['configurations'] if x['name']==name)
                doc.run('preview_configuration',configurationID=config['id'],timeout=240)
                doc.reopen(compact=True)
                assert check_solids(doc,name)
                stock(doc,codes,name,width,trays)
        if args.poses:
            check_poses(client,tmp,model,poses)
    assert original==path.read_bytes()


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('executable',nargs='?',default=DEFAULT_APP)
    parser.add_argument('--poses',action='store_true',help='Rebuild and check seven discrete motion positions')
    parser.add_argument('--drawings',type=lambda s: Path(s).resolve())
    parser.add_argument('--renders',type=lambda s: Path(s).resolve())
    verify(parser.parse_args())
