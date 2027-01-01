"""MacCad parametric modeling API and Script Studio's isolated Python worker.

Direct Python callers construct geometry with the same operations as Studio.
Studio accepts a bounded expression/statement subset. It interprets syntax
trees as data, with no bytecode execution or access to the host's globals.
"""
import ast
import inspect
import json
import math
import operator
import re
import sys
from collections import Counter
from contextvars import ContextVar
from math import atan2, cos, degrees, floor, ceil, pi, radians, sin, sqrt, tan, tau
from uuid import UUID, uuid4, uuid5

X, Y, Z = (1, 0, 0), (0, 1, 0), (0, 0, 1)
_ORIGIN = (0, 0, 0)
_DEFAULT = "turnedAluminum"
_MATERIALS = frozenset("""
default plastic steel aluminum brushedAluminum polishedSteel anodizedBlue brass copper castIron rubber
brushedTitanium satinBronze polishedGold anodizedBlack anodizedRed ceramicIvory racingEnamel texturedNylon
turnedAluminum turnedSteel turnedBrass cobaltMetallic garnetMetallic pearlWhite
glass acrylic knurledSteel knurledBrass groundSteel amberGrease frostedGlass
oilFilm wornSteel flyCutAluminum engravedBrass carbonTwill slickRubber anodizedTitanium forgedMagnesium
auroraPearl milledAluminum rossoMetallic walnut oak agedBrass leather wovenLinen mahogany
marineVarnish polishedChrome stitchedLeather brushedBronze blackLeather satinSteel hairlineSilver
engineTurnedGold emeraldGlaze midnightGlaze pianoWalnut
""".split())


class Aluminum:
    brushed = "brushedAluminum"
    turned = "turnedAluminum"
    milled = "milledAluminum"


class Steel:
    ground = "groundSteel"
    turned = "turnedSteel"
    polished = "polishedSteel"


def _check(condition, message):
    if not condition:
        raise ValueError(message)


def _number(n, low=-1e12, high=1e12):
    _check(type(n) in (int, float) and low <= n <= high, f"Expected a number between {low} and {high}.")
    return n


def _integer(n, low=1, high=2048):
    _check(_number(n, low, high) == int(n), "Expected a whole number.")
    return int(n)


def _text(s, limit=64):
    _check(type(s) is str and s.isprintable() and 0 < len(s.strip()) <= limit,
           f"Use a non-empty label of at most {limit} characters.")
    return s.strip()


def _xyz(v):
    _check(type(v) in (list, tuple) and len(v) == 3, "Expected three coordinates.")
    return tuple(_number(k, -1e7, 1e7) for k in v)


def _unit(v):
    v = _xyz(v)
    length = math.hypot(*v)
    _check(length > 1e-9, "Choose a non-zero axis.")
    return tuple(k / length for k in v)


def _add(p, v, t=1):
    return [round(a + b * t, 9) for a, b in zip(p, v)]


def _axis(axis):
    if type(axis) is str:
        axis = {"X": X, "Y": Y, "Z": Z}.get(axis.upper())
    return _unit(axis)


def color(hex, metallic=.5, roughness=.3, texture=None):
    _check(type(hex) is str and re.fullmatch(r"#[0-9A-Fa-f]{6}", hex), "Use a #RRGGBB color.")
    c = dict(hex=hex.upper(), metallic=_number(metallic, 0, 1), roughness=_number(roughness, .01, 1))
    if texture is not None:
        c["texture"] = _text(texture)
        _check(texture in ("brushed", "turned", "textured", "oxidized", "anodized", "polished",
                           "metallicFlake", "twill", "milled", "pearl", "leather", "wood", "rubber",
                           "enamel", "ceramic", "satin", "hairline", "guilloche", "glaze", "lacquer"),
               "Choose a MacCad surface texture.")
    return c


def _material(value):
    if isinstance(value, dict):
        return color(**value)
    if type(value) is str and value.startswith("#"):
        return color(value)
    _check(type(value) is str and value in _MATERIALS, "Choose a MacCad finish or #RRGGBB color.")
    return value


class _Design:
    def __init__(self, namespace=None, values=None):
        self.namespace = UUID(namespace) if namespace else uuid4()
        self.overrides = values or {}
        self.title, self.line, self.stopped = "Script", 1, None
        self.controls, self.lines = {}, {}
        self.log, self.edits, self.steps = [], [], []
        self.features, self.bodies, self.views = [], [], []
        self.group, self.joint = None, None
        self.components, self.explode, self.joints = {}, {}, []
        self.counts = Counter()
        self.live = set()
        self.output_mode = None
        self.budget = 500_000

    def charge(self, n=1):
        self.budget -= n
        _check(self.budget >= 0, "Script exceeded its work budget. Reduce repetition or split the tool.")

    def uid(self, key):
        return str(uuid5(self.namespace, key))

    def select(self, mode):
        _check(self.output_mode in (None, mode),
               "Use separate scripts for new geometry, model edits and recorded commands.")
        self.output_mode = mode

    def feature(self, key, name, kind, parameters, inputs=(), outputs=()):
        self.select("geometry")
        _check(len(self.features) < 6000, "Use at most 6,000 native features.")
        fid = self.uid("feature/" + key)
        item = dict(id=fid, name=name[:100], enabled=True, type=kind, parameters=parameters,
                    inputs=list(inputs), outputs=list(outputs))
        if self.group is not None:
            item["componentId"] = self.components[self.group]["id"]
        self.features.append(item)
        self.lines[fid] = self.line
        return fid

    def active(self, ids):
        return [bid for bid in ids if bid in self.live]

    def manifest(self):
        part = dict(schemaVersion=1, writtenWithOCCT="8.0.2", documentId=self.uid("document"),
                    displayLengthUnit="mm", revision=1, bodies=self.bodies, features=self.features,
                    payloads=[], sketchVisibility={}, savedCameraViews=self.views)
        if self.components:
            part["components"] = list(self.components.values())
        if self.joints and not self.stopped:
            part["compoundMotion"] = dict(joints=[dict(j, bodies=self.active(j["bodies"])) for j in self.joints])
        if any(g["distance"] for g in self.explode.values()):
            groups = [dict(g, bodyIds=self.active(g["bodyIds"])) for g in self.explode.values()]
            groups = [g for g in groups if g["bodyIds"]]
            if groups:
                part["explodedView"] = dict(groups=groups)
        return part

    def result(self):
        return dict(pythonVersion=sys.version.split()[0], manifest=self.manifest(), controls=list(self.controls.values()), lines=self.lines,
                    title=self.title, log=self.log, stoppedLine=self.stopped, edits=self.edits, steps=self.steps)


_context = ContextVar("maccad_design")


def _design():
    try:
        return _context.get()
    except LookupError:
        reset()
        return _context.get()


def reset(namespace=None, values=None):
    """Start an empty model in the current context (standalone Python only)."""
    _context.set(_Design(namespace, values))


def title(name):
    _design().title = _text(name)


def parameter(name, default, min, max, step=1, label=None):
    d = _design()
    key = _text(name)
    _check(key.isidentifier() and not key.startswith("_") and len(key.encode())<=128,
           "Use public Python identifiers of at most 128 UTF-8 bytes for parameters.")
    _check(len(d.controls) < 128 and key not in d.controls, "Use at most 128 uniquely named controls.")
    _check(_number(min) < _number(max), "The minimum must be less than the maximum.")
    _number(default, min, max)
    _number(step, 1e-9, max - min)
    value = _number(d.overrides.get(key, default), min, max)
    if all(float(x).is_integer() for x in (default, min, max, step)):
        value = _integer(value, min, max)
    d.controls[key] = dict(name=key, value=value, min=min, max=max, step=step,
                           label=_text(label) if label else key.replace("_", " ").capitalize())
    return value


def choice(name, choices, default=0, label=None):
    _check(type(choices) in (tuple, list) and 2 <= len(choices) <= 64, "Choose 2–64 options.")
    names = [_text(s) for s in choices]
    _check(len(set(names)) == len(names), "Choices must be unique.")
    index = parameter(name, _integer(default, 0, len(names)-1), 0, len(names)-1, label=label)
    _design().controls[name.strip()]["choices"] = names
    return names[index]


def _defaults(name, defaults):
    title(name)
    result = {}
    for key, value in defaults.items():
        n = _number(value)
        scale = max(abs(n) * 2, 10)
        step = 1 if type(n) is int else .1
        low, high = 1 if n >= 1 else -scale, scale
        if key == "teeth" and 12 <= n <= 60:
            low, high = 12, 60
        result[key] = parameter(key, n, low, high, step)
    return result


def feature(name):
    """Make the numeric defaults of a Python function editable in Script Studio."""
    def decorate(fn):
        sig = inspect.signature(fn)
        def call(*args, **kwargs):
            bound = sig.bind(*args, **kwargs)
            defaults = {k: p.default for k, p in sig.parameters.items() if k not in bound.arguments}
            return fn(*args, **kwargs, **_defaults(name, defaults))
        return call
    return decorate


def group(name, distance=0, direction=Z):
    d = _design()
    key = _text(name)
    d.group = key
    if key not in d.components:
        _check(len(d.components) < 64, "Use at most 64 groups.")
        d.components[key] = dict(id=d.uid("component/" + key), name=key)
        d.explode[key] = dict(id=d.uid("explode/" + key), name=key, bodyIds=[],
                              distance=_number(distance, 0, 1e6), direction=_axis(direction))


def joint(name, axis=X, pivot=_ORIGIN, ratios=(1, 0, 0), linear=False, parent=None):
    d = _design()
    idx = len(d.joints)
    _check(idx < 64 and type(linear) is bool, "Use up to 64 joints and a boolean linear flag.")
    if parent is not None:
        parent = _integer(parent, 0, idx-1)
    d.joints.append(dict(name=_text(name), axis=_axis(axis), pivot=_xyz(pivot), ratios=_xyz(ratios),
                         linear=linear, parent=parent, bodies=[]))
    d.joint = idx
    return idx


def fixed():
    _design().joint = None


def view(name, center, half, yaw=-56, pitch=24, exposure=.45, explodedPercent=0,
         gradientStart="#071121", gradientEnd="#46586A", lightRotation=-25, rimIntensity=176):
    d = _design()
    _check(len(d.views) < 24 and all(v["name"] != name for v in d.views), "Use up to 24 uniquely named views.")
    studio = dict(aperture=4, backdrop="customGradient", colorBounce=20, depthOfField=False,
                  draftAnalysis=False, draftAngle=3, draftDirection="+Z", environment="atelier",
                  environmentIntensity=95, environmentRotation=50, explodedPercent=_number(explodedPercent,0,100),
                  exposure=_number(exposure,-5,5), fillFilter="#CEE5FF", fillIntensity=58, filmStrength=80,
                  finish="original", focalLengthMM=75, focusOffsetMM=0, framesForHD=True, gradientAngle=30,
                  gradientEnd=color(gradientEnd)["hex"], gradientStart=color(gradientStart)["hex"],
                  keyFilter="#FFF5E0", keyIntensity=110, lightRig="gallery", lightRotation=_number(lightRotation),
                  matchEnvironment=False, occlusionRadiusMM=6, rayTracing=False, reflectionDepth=1,
                  reflectionQuality="standard", reflectionShadows=False, reflections=99, rimFilter="#FFFFFF",
                  rimIntensity=_number(rimIntensity), shadowQuality="standard", shadowSoftness=73,
                  showsAmbientOcclusion=True, showsGroundShadow=True, showsModelEdges=False, softboxLift=0,
                  softboxShape="tall", softboxSize=127, transparentPNG=False, zebraAngle=0, zebraCount=16, zebraStripes=False)
    d.views.append(dict(id=d.uid("view/" + _text(name)), name=name,
                        pose=dict(center=_xyz(center), radius=3*_number(half,.01,1e6), scale=1/3.42,
                                  yaw=math.radians(_number(yaw)), pitch=math.radians(_number(pitch,-89.9,89.9)),
                                  projection="perspective", studio=studio)))


def BoltCircle(count, diameter, phase=0):
    n = _integer(count, 1, 256)
    _design().charge(n)
    r = _number(diameter, .001, 1e6) / 2
    angles = (_number(phase) + math.tau*i/n for i in range(n))
    return [(r*math.cos(a), r*math.sin(a)) for a in angles]


def Grid(columns, rows, dx, dy):
    nx, ny = _integer(columns), _integer(rows)
    _check(nx*ny <= 256, "Use at most 256 grid points.")
    _design().charge(nx*ny)
    return [((i-(nx-1)/2)*_number(dx), (j-(ny-1)/2)*_number(dy)) for j in range(ny) for i in range(nx)]


def _plane(axis):
    _check(axis in (X, Y, Z), "Choose X, Y or Z for this profile.")
    return (Y,Z) if axis == X else (X,Z) if axis == Y else (X,Y)


def _ref(body, role="target"):
    _check(isinstance(body, _Body) and body.design is _design() and body.bid in _design().live,
           "Use a body that has not already been consumed.")
    return dict(kind="body", bodyId=body.bid, featureId=body.fid, role=role)


class _Body:
    def __init__(self, name, material, center, axis, length, profile=None, kind="spatial", params=None,
                 screw=None):
        d = self.design = _design()
        _check(len(d.bodies) < 2048, "Use at most 2,048 bodies including tools.")
        self.center, self.axis, self.length = _xyz(center), _axis(axis), _number(length, .001, 1e6)
        self.name = _text(name)
        label = json.dumps([d.group, self.name])
        d.counts[label] += 1
        self.key = f"{label}/{d.counts[label]}"
        self.bid = d.uid("body/" + self.key)
        self.record = dict(id=self.bid, name=self.name, visible=True)
        self.material = material
        self.index = 0
        inputs = []
        prefix = {"spatial":"spatial", "spurGear":"spur-gear", "leadScrew":"lead-screw",
                  "matchingNut":"matching-nut"}[kind]
        if screw is not None:
            inputs.append(_ref(screw))
        if profile is not None:
            path = dict(smooth=False, closed=False,
                        stations=[dict(point=_add(self.center, self.axis, t*length)) for t in (-.5,.5)])
            source = d.feature(self.key+"/path", self.name+" · axis", "spatial", {"path":{"_0":path}})
            inputs.append(dict(kind="feature", role="source", featureId=source))
            params = {"loft":{"_0":dict(dict(railCount=0, endScale=1, twist=0, wall=0, ruled=False), **profile)}}
        key = self.key+"/shape"
        output = dict(bodyId=self.bid, disposition="create", provenanceKey=prefix+"/"+d.uid("feature/"+key))
        self.fid = d.feature(key, self.name, kind, params, inputs, [output])
        d.bodies.append(self.record)
        d.live.add(self.bid)
        if d.group:
            d.explode[d.group]["bodyIds"].append(self.bid)
        if d.joint is not None:
            d.joints[d.joint]["bodies"].append(self.bid)
        if not profile and screw is None:
            _plane(self.axis)
            rotation = (0,math.pi/2,0) if self.axis == X else (-math.pi/2,0,0) if self.axis == Y else _ORIGIN
            # Native screw and gear features begin on the XY plane.
            p = tuple(_add(self.center,self.axis,-length/2))
            if p != _ORIGIN or rotation != _ORIGIN:
                self._update("transform", dict(translation=p, rotation=rotation))

    @property
    def material(self):
        return self.record["appearance"]

    @material.setter
    def material(self, value):
        self.record["appearance"] = _material(value)

    def _update(self, kind, parameters, tools=()):
        inputs = [_ref(self)] + [_ref(b,"tool") for b in tools]
        _check(len(set(b["bodyId"] for b in inputs)) == len(inputs), "Select distinct target and tool bodies.")
        output = dict(bodyId=self.bid, disposition="update", provenanceKey="target/"+self.bid)
        self.index += 1
        label = self.name+" · "+parameters.get("operation",kind)
        self.fid = self.design.feature(f"{self.key}/{self.index}", label, kind, parameters, inputs, [output])
        self.design.live.difference_update(b.bid for b in tools)
        return self

    def _combine(self, action, tools):
        _check(0 < len(tools) <= 256, "Choose between 1 and 256 tools.")
        return self._update("boolean", dict(operation=action), tools)

    def cut(self, *tools):
        return self._combine("cut", tools)

    def join(self, *tools):
        return self._combine("union", tools)

    def intersect(self, tool):
        return self._combine("intersect", (tool,))

    def move(self, delta):
        self.center = _add(self.center, _xyz(delta))
        return self._update("transform", dict(translation=delta, rotation=_ORIGIN))

    def hole(self, diameter, at=(0,0), **options):
        return self.holes([at], diameter, **options)

    def holes(self, pattern, diameter, depth=None, counterbore=None):
        u,v = _plane(self.axis)
        _check(type(pattern) in (list,tuple) and 0 < len(pattern) <= 256, "Use 1–256 hole points.")
        depth = self.length if depth is None else _number(depth, .001, self.length)
        def bits(dia, h):
            tools = []
            extension = .1 if h == self.length else 0
            end = _add(self.center,self.axis,(self.length-h+.1-extension)/2)
            for x,y in pattern:
                center = _add(_add(end,u,_number(x)),v,_number(y))
                tools.append(Cylinder(dia,h+.1+extension,center=center,axis=self.axis,name="Drill"))
            self.cut(*tools)
        bits(diameter, depth)
        if counterbore is not None:
            size,h = counterbore
            _check(_number(size) > diameter and .001 <= _number(h) < depth, "Counterbore must be wider and shallower.")
            bits(size,h)
        return self


def Box(width, depth, height, radius=0, center=_ORIGIN, axis=Z, name="Box", material=_DEFAULT, angle=0):
    dims = dict(zip((X,Y,Z), (_number(d,.001,1e6) for d in (width,depth,height))))
    axis = _axis(axis)
    u,v = _plane(axis)
    w,h = dims[u], dims[v]
    r = _number(radius, 0, min(w,h)/2)
    c,s = math.cos(_number(angle)), math.sin(angle)
    polygon = []
    for i,(a,b) in enumerate(((1,1),(-1,1),(-1,-1),(1,-1))):
        for j in range(7 if r else 1):
            t = (i+j/6)*math.pi/2
            x,y = a*(w/2-r)+r*math.cos(t), b*(h/2-r)+r*math.sin(t)
            point = [round(c*x-s*y,9),round((s*x+c*y)*(-1 if axis == Y else 1),9)]
            if point not in polygon:
                polygon.append(point)
    profile = dict(profile="polygon", polygon=polygon, width=w, height=h, up=u)
    return _Body(name,material,center,axis,dims[axis],profile)


def Cylinder(diameter, height, bore=0, center=_ORIGIN, axis=Z, name="Cylinder", material=_DEFAULT, taper=1):
    width = _number(diameter,.001001,1e5)
    end = _number(taper,.001,100)
    wall = (width-bore)/2 if _number(bore,0,width-.001) else 0
    _check(not wall or 2*wall < min(width,width*end)-.001, "Check the bore at the narrow end of the taper.")
    profile = dict(profile="circle", width=width, height=width, wall=wall, endScale=end)
    return _Body(name,material,center,axis,height,profile)


def Gear(teeth, module, width, bore=0, center=_ORIGIN, axis=Z, name="Gear", material="groundSteel",
         phase=0, rim=0, thinning=None):
    _number(rim, 0, 1000)
    params = dict(teeth=_integer(teeth,34 if rim else 12,60),module=_number(module,.5,5), faceWidth=_number(width,.1,1000),
                  boreDiameter=_number(bore,0,0 if rim else module*(teeth-2.5)-.2),
                  phase=_number(phase,-tau,tau), toothThinning=.20*module if thinning is None else _number(thinning,0,.25*module))
    if rim:
        params["rimThickness"] = _number(rim,.1,1000)
    return _Body(name,material,center,axis,width,kind="spurGear",params=params)


def LeadScrew(diameter, pitch, length, starts=1, hand="right", family="trapezoidal",
              center=_ORIGIN, axis=Z, name="Lead screw", material="turnedSteel"):
    _check(hand in ("right","left") and family in ("acme","trapezoidal"), "Choose screw hand and family.")
    n = _integer(starts,1,4)
    p = _number(pitch,.5,6)
    params = dict(nominalDiameter=_number(diameter,3*p,50), pitch=p, starts=n, hand=hand, family=family,
                  length=_number(length,5*p,(10 if n >= 3 else 14)*p))
    return _Body(name,material,center,axis,length,kind="leadScrew",params=params)


def MatchingNut(screw, length, clearance, name="Matching nut", material="turnedBrass"):
    """Build beside a native screw before it moves off its original XY plane."""
    _ref(screw)
    source = next(f for f in reversed(screw.design.features) if f["id"] == screw.fid)
    _check(source["type"] == "leadScrew", "Use an unmodified Z lead screw centered at (0, 0, length/2).")
    spec = source["parameters"]
    pitch = spec["pitch"]
    span = _number(length, 4.75*pitch, min(spec["length"]-pitch, (6 if spec["starts"] >= 3 else 8)*pitch))
    gap = _number(clearance, .025*pitch, .1*pitch)
    center = (spec["nominalDiameter"] + 2*pitch, 0, span/2)
    return _Body(name,material,center,Z,span,kind="matchingNut",screw=screw,
                 params=dict(length=span,radialClearance=gap))


def show(*bodies):
    """Return the entire native manifest, including construction history."""
    for body in bodies:
        _ref(body)
    return _design().manifest()


def model_edit(name, value):
    d = _design()
    d.select("edits")
    _check(len(d.edits)<256, "Use at most 256 edits.")
    d.edits.append(dict(parameter=_text(name), value=_number(value)))


def finish_body(body, material):
    d = _design()
    d.select("edits")
    _check(len(d.edits)<256, "Use at most 256 edits.")
    _check(type(material) is str and material in _MATERIALS, "Choose a MacCad finish name.")
    d.edits.append(dict(body=_text(body), finish=material))


def _data(value, depth=0):
    _design().charge(5)
    _check(depth <= 16, "Plan data is nested too deeply.")
    if type(value) in (tuple,list):
        return [_data(v,depth+1) for v in value]
    if type(value) is dict:
        _design().charge(sum(len(_text(k,128)) for k in value))
        return {_text(k,128):_data(v,depth+1) for k,v in value.items()}
    if type(value) is str:
        _design().charge(len(value))
        return value
    if value is None or type(value) is bool:
        return value
    return _number(value)


def command(name, arguments, alias=None):
    d = _design()
    d.select("steps")
    _check(len(d.steps)<256 and type(arguments) is dict, "Use at most 256 commands with dictionary arguments.")
    step = dict(command=_text(name), arguments=_data(arguments))
    if alias is not None:
        step["as"] = _text(alias)
    d.steps.append(step)


def _scalar(value):
    if value is None or type(value) is bool:
        return value
    if type(value) is str:
        _check(len(value)<=1024, "Keep strings within 1,024 characters.")
        return value
    return _number(value)


def _print(*args):
    d = _design()
    text = " ".join(str(_scalar(v)) for v in args)
    _check(len(d.log)<256 and len(text)<=1024, "Keep the log within 256 lines of 1,024 characters.")
    d.log.append(text)


def _seq(value):
    _check(type(value) in (str,tuple,list,range) and len(value)<=2048, "Use a sequence of at most 2,048 items.")
    _design().charge(len(value))
    return value


def _range(*args):
    return _seq(range(*(_integer(x,-1000000,1000000) for x in args)))


def _numbers(args):
    items = _seq(args[0]) if len(args)==1 else args
    return [_number(x) for x in items]


def _show(*bodies):
    for body in bodies:
        _ref(body)


def _round(value, digits=None):
    return round(_number(value), None if digits is None else _integer(digits,-12,12))


_API = {f.__name__: f for f in (
    Box,Cylinder,Gear,LeadScrew,MatchingNut,BoltCircle,Grid,color,group,title,joint,fixed,view,
    parameter,choice,model_edit,finish_body,command,
    sin,cos,tan,atan2,radians,degrees,floor,ceil,sqrt
)}
_CALLS = dict(_API, show=_show, print=_print, range=_range, round=_round, abs=abs,
              len=lambda x:len(_seq(x)), enumerate=lambda x:list(enumerate(_seq(x))),
              min=lambda *xs:min(_numbers(xs)), max=lambda *xs:max(_numbers(xs)),
              sum=lambda xs:sum(_numbers((xs,))), str=lambda x:str(_scalar(x)),
              int=lambda x:int(_scalar(x)), float=lambda x:float(_scalar(x)))
_CONSTANTS = dict(X=X,Y=Y,Z=Z,pi=pi,tau=tau)
__all__ = [*_API,*_CONSTANTS,"feature","show","reset","run","Aluminum","Steel"]
_MATERIAL_CONSTANTS = {(k,n):v for k,c in (("Aluminum",Aluminum),("Steel",Steel))
                       for n,v in vars(c).items() if not n.startswith("_")}
_METHODS = {n:getattr(_Body,n) for n in ("cut","join","intersect","move","hole","holes")}
_ARITHMETIC = {ast.Add:operator.add, ast.Sub:operator.sub, ast.Mult:operator.mul, ast.Div:operator.truediv,
               ast.FloorDiv:operator.floordiv, ast.Mod:operator.mod, ast.Pow:operator.pow}
_COMPARE = {ast.Gt:operator.gt, ast.GtE:operator.ge, ast.Lt:operator.lt, ast.LtE:operator.le,
            ast.Eq:operator.eq, ast.NotEq:operator.ne}


def _binary(op, left, right):
    if type(op) is ast.Add and type(left) is type(right) is str:
        return _scalar(left+right)
    _check(type(op) in _ARITHMETIC, "Unsupported arithmetic operator.")
    if type(op) is ast.Pow:
        _number(right,-20,20)
    return _number(_ARITHMETIC[type(op)](_number(left),_number(right)))


def _compare(op, left, right):
    if type(op) in (ast.In, ast.NotIn):
        _scalar(left)
        if type(right) in (dict,str):
            found = left in right
        else:
            found = any(left == _scalar(v) for v in _seq(right))
        return found if type(op) is ast.In else not found
    _check(type(op) in _COMPARE, "Use == or != for equality.")
    if type(left) in (tuple,list) and type(right) in (tuple,list):
        return _COMPARE[type(op)]([_scalar(i) for i in _seq(left)],[_scalar(i) for i in _seq(right)])
    return _COMPARE[type(op)](_scalar(left),_scalar(right))


class _Stopped(Exception):
    pass


class _Returned(Exception):
    pass


class _Interpreter:
    """Interpret only the listed syntax. Never compile a script or resolve Python attributes."""
    def __init__(self, design, stop):
        self.d, self.stop = design, stop
        self.module, self.funcs = {}, {}
        self.scope = self.module
        self.depth = 0

    def declare(self, node):
        args = node.args
        _check(not self.depth and not (args.vararg or args.kwarg or args.kwonlyargs or args.posonlyargs
              or node.returns or any(a.annotation for a in args.args)), "Use simple top-level function definitions.")
        _check(node.name not in _CALLS, "Choose a function name distinct from the API.")
        label = None
        if node.decorator_list:
            dec = node.decorator_list[0]
            _check(len(node.decorator_list)==1 and isinstance(dec,ast.Call) and isinstance(dec.func,ast.Name)
                   and dec.func.id=="feature" and len(dec.args)==1 and not dec.keywords,
                   "Use @feature('Title') as the only decorator.")
            label = _text(self.expr(dec.args[0]))
        names = [a.arg for a in args.args]
        _check(len(names)==len(set(names)) and len(names)<=64, "Use up to 64 unique arguments.")
        defaults = {n:self.expr(v) for n,v in zip(names[len(names)-len(args.defaults):],args.defaults)}
        self.funcs[node.name] = node.body,names,defaults,label

    def invoke(self, name, args, kwargs):
        body,names,defaults,label = self.funcs[name]
        _check(self.depth < 20, "Limit calls to 20 nested functions.")
        _check(len(args)<=len(names) and all(k in names[len(args):] for k in kwargs),
               f"Check the arguments to {name}.")
        bound = dict(zip(names,args))
        bound.update(kwargs)
        missing = {k:v for k,v in defaults.items() if k not in bound}
        bound.update(_defaults(label, missing) if label else missing)
        _check(len(bound)==len(names), f"Missing arguments to {name}.")
        previous, line = self.scope, self.d.line
        self.scope = bound
        self.depth += 1
        try:
            self.block(body)
        except _Returned as ret:
            result = ret.args[0]
        else:
            result = None
        self.depth -= 1
        self.scope, self.d.line = previous,line
        return result

    def call(self, node):
        fn = node.func
        _check(len(node.args)+len(node.keywords) <= 64, "Limit calls to 64 arguments.")
        if isinstance(fn,ast.Attribute):
            receiver = self.expr(fn.value)
            _check(type(receiver) is _Body and fn.attr in _METHODS, "Unknown CAD operation.")
        else:
            _check(isinstance(fn,ast.Name), "Call a named function.")
        args = [self.expr(v) for v in node.args]
        kwargs = {}
        for kw in node.keywords:
            _check(kw.arg and kw.arg not in kwargs, "Use distinct keyword arguments.")
            kwargs[kw.arg] = self.expr(kw.value)
        self.d.line = node.lineno
        if isinstance(fn,ast.Attribute):
            return _METHODS[fn.attr](receiver,*args,**kwargs)
        if fn.id in self.funcs:
            return self.invoke(fn.id,args,kwargs)
        _check(fn.id in _CALLS, f"Unknown function '{fn.id}'.")
        value = _CALLS[fn.id](*args,**kwargs)
        return _scalar(value) if type(value) in (int,float,str) else value

    def expr(self, n):
        self.d.charge()
        self.d.line = n.lineno
        if isinstance(n,ast.Constant):
            return _scalar(n.value)
        if isinstance(n,ast.Name):
            for env in (self.scope,self.module,_CONSTANTS):
                if n.id in env:
                    return env[n.id]
            raise ValueError(f"Unknown name '{n.id}'.")
        if isinstance(n,ast.Attribute):
            if isinstance(n.value,ast.Name) and (n.value.id,n.attr) in _MATERIAL_CONSTANTS:
                return _MATERIAL_CONSTANTS[n.value.id,n.attr]
            obj = self.expr(n.value)
            _check(type(obj) is _Body and n.attr=="material", "Only body.material can be read.")
            return obj.material
        if isinstance(n,ast.Call):
            return self.call(n)
        if isinstance(n,ast.UnaryOp):
            value = self.expr(n.operand)
            if isinstance(n.op,ast.Not):
                return not value
            _check(isinstance(n.op,(ast.UAdd,ast.USub)), "Use unary +, - or not.")
            return -_number(value) if isinstance(n.op,ast.USub) else _number(value)
        if isinstance(n,ast.BinOp):
            return _binary(n.op,self.expr(n.left),self.expr(n.right))
        if isinstance(n,ast.BoolOp):
            for term in n.values:
                result = self.expr(term)
                if bool(result)==isinstance(n.op,ast.Or):
                    break
            return result
        if isinstance(n,ast.Compare):
            left = self.expr(n.left)
            for op,right in zip(n.ops,n.comparators):
                value = self.expr(right)
                if not _compare(op,left,value):
                    return False
                left = value
            return True
        if isinstance(n,ast.IfExp):
            return self.expr(n.body if self.expr(n.test) else n.orelse)
        if isinstance(n,(ast.List,ast.Tuple)):
            _check(len(n.elts)<=2048, "Use at most 2,048 elements.")
            seq = [self.expr(v) for v in n.elts]
            return tuple(seq) if isinstance(n,ast.Tuple) else seq
        if isinstance(n,ast.Dict):
            _check(len(n.keys)<=256 and all(n.keys), "Use explicit dictionaries of at most 256 items.")
            return {_scalar(self.expr(k)):self.expr(v) for k,v in zip(n.keys,n.values)}
        if isinstance(n,ast.Subscript):
            seq,key = self.expr(n.value), _scalar(self.expr(n.slice))
            _check(type(seq) in (tuple,list,dict,str,range), "Index a sequence or dictionary.")
            return seq[key]
        if isinstance(n,ast.JoinedStr):
            out = ""
            for item in n.values:
                if isinstance(item,ast.FormattedValue):
                    _check(item.conversion==-1 and item.format_spec is None, "Use simple f-string substitutions.")
                    value = _scalar(self.expr(item.value))
                else:
                    value = item.value
                out = _scalar(out+str(value))
            return out
        raise ValueError(f"{type(n).__name__} expressions are unavailable in Script Studio.")

    def assign(self, node, value):
        if isinstance(node,ast.Name):
            self.scope[node.id] = value
        elif isinstance(node,(ast.Tuple,ast.List)):
            items = _seq(value)
            _check(len(node.elts)==len(items), "Unpacking requires the same number of values.")
            for target,item in zip(node.elts,items):
                self.assign(target,item)
        elif isinstance(node,ast.Attribute):
            body = self.expr(node.value)
            _check(type(body) is _Body and node.attr=="material", "Only body.material can be assigned.")
            body.material = value
        else:
            raise ValueError("Assign to names or body.material.")

    def block(self, statements):
        for node in statements:
            self.d.charge()
            self.d.line = node.lineno
            if self.stop == node.lineno:
                self.d.stopped = self.stop
                raise _Stopped()
            if isinstance(node,ast.ImportFrom):
                _check(not self.depth and node.level==0 and node.module=="maccad" and len(node.names)==1
                       and node.names[0].name=="*", "Only 'from maccad import *' is supported.")
            elif isinstance(node,ast.FunctionDef):
                self.declare(node)
            elif isinstance(node,ast.Assign):
                value = self.expr(node.value)
                for target in node.targets:
                    self.assign(target,value)
            elif isinstance(node,ast.AugAssign) and isinstance(node.target,ast.Name):
                self.assign(node.target, _binary(node.op,self.expr(node.target),self.expr(node.value)))
            elif isinstance(node,ast.Expr):
                self.expr(node.value)
            elif isinstance(node,ast.For):
                for item in _seq(self.expr(node.iter)):
                    self.assign(node.target,item)
                    self.block(node.body)
                self.block(node.orelse)
            elif isinstance(node,ast.If):
                self.block(node.body if self.expr(node.test) else node.orelse)
            elif isinstance(node,ast.Return) and self.depth:
                raise _Returned(self.expr(node.value) if node.value else None)
            elif not isinstance(node,ast.Pass):
                raise ValueError(f"{type(node).__name__} is unavailable in Script Studio.")


def run(source, values=None, namespace=None, stopLine=None):
    """Build a Script Studio result without executing user-supplied Python bytecode."""
    design, token = None, None
    try:
        _check(type(source) is str and len(source.encode())<=131072, "Use at most 128 KiB of source.")
        _check(values is None or type(values) is dict and len(values)<=128, "Supply up to 128 control overrides.")
        if stopLine is not None:
            _integer(stopLine,1,131072)
        design = _Design(namespace,values)
        token = _context.set(design)
        tree = ast.parse(source,filename="Script")
        _check(sum(1 for _ in ast.walk(tree))<=40000, "Split large scripts into smaller tools.")
        if stopLine is not None:
            stopLine = min((n.lineno for n in ast.walk(tree)
                            if isinstance(n,ast.stmt) and n.lineno >= stopLine), default=None)
        try:
            _Interpreter(design,stopLine).block(tree.body)
        except _Stopped:
            pass
        return design.result()
    except Exception as exc:
        line = getattr(exc,"lineno",None) or (design.line if design else 1)
        return dict(error=str(exc)[:512] or type(exc).__name__, line=line)
    finally:
        if token is not None:
            _context.reset(token)


if __name__ == "__main__":
    try:
        _check(sys.version_info >= (3, 9), "Select an installed Python 3.9 or newer.")
        raw = sys.stdin.buffer.read(512*1024+1)
        _check(len(raw)<=512*1024, "Request exceeds 512 KiB.")
        result = run(**json.loads(raw))
        print(json.dumps(result,allow_nan=False,separators=(",",":")))
    except Exception as exc:
        print(json.dumps(dict(error=str(exc)[:512], line=1)))

# Trusted Python only. The Studio interpreter's explicit _CALLS table never
# exposes this client, the filesystem, or any process-launching functions.
class Document:
    """A native MacCad document controlled through a local MCP session."""

    def __init__(self, session):
        self.session = session

    def script(self, action, **options):
        if "values" in options:
            options["values"] = [dict(name=k, value=v) for k, v in options["values"].items()]
        return self.session.edit("script_studio", action=action, **options)

    def preview(self, source=None, **values):
        options = {"source": source} if source is not None else {}
        if values:
            options["values"] = values
        result = self.script("preview", **options)
        if not result["canApply"]:
            raise ValueError(f"Line {result.get('errorLine', '?')} — {result['status']}")
        return result

    def apply(self, review):
        return self.script("apply", reviewID=review["reviewID"])

    def study(self, driver, samples):
        return self.script("study", driver=driver, samples=list(samples))["samples"]

    def check_assembly(self):
        return self.session.edit("check_assembly")

    def export(self, path):
        from pathlib import Path
        path = Path(path).resolve()
        return self.session.edit("export_model", format=path.suffix[1:].lower(), path=str(path))

    def save(self, path):
        from pathlib import Path
        return self.session.save(Path(path).resolve())


def document(path=None, *, app="/Applications/MacCad.app", mode="headless"):
    """Start a local app process with an empty document or a disposable copy."""
    from contextlib import contextmanager
    from maccad_mcp import DocSession, temp_client

    @contextmanager
    def opened():
        with temp_client(app, "--mcp-mode", mode, name="MacCad Python") as (client, folder):
            session = DocSession.new(client) if path is None else DocSession.open_copy(client, path, folder)
            with session:
                yield Document(session)
    return opened()
