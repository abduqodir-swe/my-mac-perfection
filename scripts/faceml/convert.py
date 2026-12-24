# ONNX → Core ML без посредников: сеть из 88 узлов восьми видов.
import sys, numpy as np, onnx, torch, torch.nn.functional as F, coremltools as ct
from coremltools.converters.mil import Builder as mb
from PIL import Image
src, out = sys.argv[1], sys.argv[2]
m = onnx.load(src); g = m.graph
W = {t.name: onnx.numpy_helper.to_array(t).astype(np.float32) for t in g.initializer}
A = lambda n: {a.name: onnx.helper.get_attribute_value(a) for a in n.attribute}

def run_torch(x, stop=None):
    v = {'data': torch.tensor(x)}
    w = lambda k: torch.tensor(W[k])
    for n in g.node:
        i, a = n.input, A(n); t = n.op_type
        if t == 'Sub': r = v[i[0]] - w(i[1])
        elif t == 'Mul': r = v[i[0]] * w(i[1])
        elif t == 'Conv': r = F.conv2d(v[i[0]], w(i[1]), w(i[2]) if len(i) > 2 else None, a['strides'], a['pads'][0], 1, a.get('group', 1))
        elif t == 'BatchNormalization': r = F.batch_norm(v[i[0]], w(i[3]), w(i[4]), w(i[1]), w(i[2]), False, 0, a['epsilon'])
        elif t == 'PRelu': r = F.prelu(v[i[0]], w(i[1]).flatten())
        elif t == 'Dropout': r = v[i[0]]
        elif t == 'Flatten': r = v[i[0]].flatten(1)
        elif t == 'Gemm': r = v[i[0]] @ w(i[1]).T + w(i[2])
        v[n.output[0]] = r
    return v

rng = np.random.default_rng(1)
yy, xx = np.mgrid[0:112, 0:112]
imgs = [np.stack([(np.sin(xx / a + c) + np.cos(yy / b)) * 60 + 127 for c in (0, 1, 2)], -1).astype(np.uint8) for a, b in ((9, 14), (23, 7), (31, 40))]
imgs.append(np.clip(rng.normal(120, 40, (112, 112, 3)), 0, 255).astype(np.uint8))
X = lambda i: np.transpose(i, (2, 0, 1))[None].astype(np.float32)
cos = lambda a, b: float(a.ravel() @ b.ravel() / np.linalg.norm(a) / np.linalg.norm(b))
with torch.no_grad(): mine = [run_torch(X(i)) for i in imgs]

truth = [v['fc1'].numpy().ravel() for v in mine]

@mb.program(input_specs=[mb.TensorSpec(shape=(1, 3, 112, 112))], opset_version=ct.target.macOS15)
def prog(face):
    v = {'data': face}
    for n in g.node:
        i, a, t, o = n.input, A(n), n.op_type, n.output[0]
        if t == 'Sub': r = mb.sub(x=v[i[0]], y=np.float32(W[i[1]].item()))
        elif t == 'Mul': r = mb.mul(x=v[i[0]], y=np.float32(W[i[1]].item()))
        elif t == 'Conv':
            p = a['pads'][0]; kw = {'bias': W[i[2]]} if len(i) > 2 else {}
            r = mb.conv(x=v[i[0]], weight=W[i[1]], strides=a['strides'], pad_type='custom', pad=[p] * 4, groups=a.get('group', 1), **kw)
        elif t == 'BatchNormalization':
            x = v[i[0]]; flat = len(x.shape) == 2
            if flat: x = mb.expand_dims(x=x, axes=[2, 3])
            r = mb.batch_norm(x=x, mean=W[i[3]], variance=W[i[4]], gamma=W[i[1]], beta=W[i[2]], epsilon=np.float32(a['epsilon']))
            if flat: r = mb.squeeze(x=r, axes=[2, 3])
        elif t == 'PRelu': r = mb.prelu(x=v[i[0]], alpha=W[i[1]].ravel())
        elif t == 'Dropout': r = v[i[0]]
        elif t == 'Flatten': r = mb.reshape(x=v[i[0]], shape=[1, -1])
        elif t == 'Gemm': r = mb.linear(x=v[i[0]], weight=W[i[1]], bias=W[i[2]])
        v[o] = r
    return mb.identity(x=v['fc1'], name='embedding')

ml = ct.convert(prog, inputs=[ct.ImageType(name='face', shape=(1, 3, 112, 112), color_layout=ct.colorlayout.RGB)],
                outputs=[ct.TensorType(name='embedding', dtype=np.float32)],
                minimum_deployment_target=ct.target.macOS15, compute_precision=ct.precision.FLOAT16)
def check(model, name):
    e = [model.predict({'face': Image.fromarray(i)})['embedding'].ravel() for i in imgs]
    print(name, [round(cos(a, b), 5) for a, b in zip(truth, e)]); return e
check(ml, 'coreml float16')
ml.author = 'Yaoyao Zhong et al. (SFace), OpenCV Zoo'; ml.license = 'Apache-2.0'; ml.version = '2021dec'
ml.short_description = 'Face embedding, 128 numbers. Input: aligned 112x112 RGB face.'
ml.save(out)
