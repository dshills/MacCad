#!/usr/bin/env python3
"""Rebuild, compare and apply family cells against actual pin and crank geometry."""
import sys
from maccad_mcp import DocSession, find_example, temp_client


def check(client, folder, example, column, record, field, first, second):
    with DocSession.open_copy(client, find_example(example), folder) as doc:
        source = doc.manifest()
        target = next(x["id"] for x in source[record] if x["name"] == field)
        original = doc.call("list_configurations")["configurations"]
        def row(n, value):
            return dict(name="Workshop "+str(n), values=[], family=dict(partNumber=example+"-0"+str(n)),
                        options=[dict(kind=column, target=target, value=str(value))])
        doc.run("edit_configuration", rows=[row(1, first),row(2, second)])
        saved = doc.call("list_configurations")["configurations"][-2:]
        ids = [item["id"] for item in saved]
        a,b = doc.edit("compare_configurations",configurationIDs=ids)["rows"]
        print(example,column,[(r["name"],r.get("diagnostic"),len(r.get("bodies",[]))) for r in (a,b)])
        assert not a.get("diagnostic") and not b.get("diagnostic")
        if column == "patternCount":
            assert len(a["bodies"]) == 13 and len(b["bodies"]) == 10
        else:
            assert len(a["bodies"]) == len(b["bodies"]) and a["bodies"] != b["bodies"]
        doc.run("preview_configuration",configurationID=ids[1])
        doc.undo()
        doc.undo()
        assert doc.call("list_configurations")["configurations"] == original
        doc.save()


if __name__ == "__main__":
    with temp_client(sys.argv[1],name="families",isolate_home=True) as (client, folder):
        check(client,folder,"06","patternCount","features","Matching Pin Grid",4,3)
        check(client,folder,"224","jointPosition","assemblyJoints","Main pivot",0,30)
