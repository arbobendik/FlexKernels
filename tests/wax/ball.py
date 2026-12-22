# A white wax ball of radius 1: env SKY (radiance), LAMP (none|point|sun|area|mesh), LSIZE, SIZE, SPP, SCALE (radius of
# scattering), IOR, ROUGH, RESTIR, WEIGHT, COLOR, SPLITS (requests). Prints the picture's middle and mean
import bpy, bmesh, numpy, os, sys, time
E = lambda k, d: type(d)(os.environ.get(k, d))
s = bpy.context.scene
for o in list(bpy.data.objects): bpy.data.objects.remove(o)
s.render.engine = 'FLEX'
size = E('SIZE', 16)
s.render.resolution_x = s.render.resolution_y = size
s.flex_samples = E('SPP', 4)
c = s.cycles
c.max_bounces = E('BOUNCES', 12)
for n, v in zip(('diffuse', 'glossy', 'transmission', 'volume', 'transparent_max'), eval(E('LIMITS', '(4, 4, 12, 0, 8)'))):
    setattr(c, n + '_bounces', v)
p = bpy.context.preferences.addons['bl_ext.user_default.flex_cuda_pt'].preferences
p.device = E('DEVICE', 'OPTIX')
for n in dir(s):
    if n.startswith('flex_'): print('SET', n, getattr(s, n))
if hasattr(s, 'flex_restir'): s.flex_restir = bool(E('RESTIR', 1))
if hasattr(s, 'flex_denoise') and E('DENOISE', '') == '0': s.flex_denoise = 'NONE'
w = s.world = bpy.data.worlds.new('w'); w.use_nodes = True
w.node_tree.nodes['Background'].inputs['Color'].default_value = (1, 1, 1, 1)
w.node_tree.nodes['Background'].inputs['Strength'].default_value = E('SKY', 0.0)
me, bm = bpy.data.meshes.new('ball'), bmesh.new()
bm.loops.layers.uv.new()
bmesh.ops.create_uvsphere(bm, u_segments=96, v_segments=48, radius=1)
bm.to_mesh(me); me.shade_smooth()
m = bpy.data.materials.new('wax'); m.use_nodes = True
b = m.node_tree.nodes['Principled BSDF'].inputs
g = E('COLOR', 1.0)
b['Base Color'].default_value = (g, g, g, 1)
b['Subsurface Weight'].default_value = E('WEIGHT', 1.0)
b['Subsurface Radius'].default_value = (1, 1, 1)
b['Subsurface Scale'].default_value = E('SCALE', 0.1)
b['IOR'].default_value = E('IOR', 1.0)
b['Roughness'].default_value = E('ROUGH', 0.5)
me.materials.append(m)
ball = bpy.data.objects.new('ball', me); s.collection.objects.link(ball)
kind = E('LAMP', 'none')
if kind == 'mesh':
    q = bpy.data.meshes.new('emit'); bm = bmesh.new(); bmesh.ops.create_grid(bm, size=0.5); bm.to_mesh(q)
    e = bpy.data.materials.new('e'); e.use_nodes = True
    e.node_tree.nodes['Principled BSDF'].inputs['Emission Color'].default_value = (1, 1, 1, 1)
    e.node_tree.nodes['Principled BSDF'].inputs['Emission Strength'].default_value = 50
    q.materials.append(e); l = bpy.data.objects.new('l', q); s.collection.objects.link(l)
    l.location = (0, 0, 4); l.rotation_euler = (3.14159265, 0, 0)
elif kind != 'none':
    d = bpy.data.lights.new('l', kind.upper()); d.energy = E('POWER', 1000.0)
    if kind == 'sun': d.angle = E('LSIZE', 0.01)
    elif kind == 'area': d.size = E('LSIZE', 0.5)
    else: d.shadow_soft_size = E('LSIZE', 0.1)
    l = bpy.data.objects.new('l', d); s.collection.objects.link(l); l.location = (0, 0, 4)
cam = bpy.data.objects.new('cam', bpy.data.cameras.new('cam')); s.collection.objects.link(cam); s.camera = cam
if E('CAM', 'side') == 'top': cam.location, cam.rotation_euler = (0, 0, 10), (0, 0, 0)
else: cam.location, cam.rotation_euler = (0, -10, 0), (1.5707963, 0, 0)
cam.data.type = 'PERSP'; cam.data.angle = E('ANGLE', 0.18)
s.render.image_settings.file_format = 'OPEN_EXR'
s.render.filepath = os.environ.get('OUT', '/tmp/wax') + '.exr'
t = time.time()
bpy.ops.render.render(write_still=True)
im = bpy.data.images.load(s.render.filepath)
a = numpy.array(im.pixels[:]).reshape(size, size, 4)[..., :3]
k = size // 4
print('WAX', 'lamp', kind, 'middle', a[k:-k, k:-k].mean((0, 1)), 'mean', a.mean(), 'max', a.max(), 'finite', numpy.isfinite(a).all(),
    '%.1f s' % (time.time() - t), flush=True)
