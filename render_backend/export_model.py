import sys, urllib.request
import torch
import numpy as np
import onnx
import onnxruntime as ort
sys.path.insert(0, "/src/Depth-Anything-V2/metric_depth")
from depth_anything_v2.dpt import DepthAnythingV2

torch.set_num_threads(1)
url = "https://huggingface.co/depth-anything/Depth-Anything-V2-Metric-Hypersim-Small/resolve/main/depth_anything_v2_metric_hypersim_vits.pth"
urllib.request.urlretrieve(url, "/tmp/model.pth")
model = DepthAnythingV2(encoder="vits", features=64, out_channels=[48,96,192,384], max_depth=20)
model.load_state_dict(torch.load("/tmp/model.pth", map_location="cpu", weights_only=True), strict=True)
model.eval()
torch.manual_seed(42)
x = torch.randn(1,3,350,266)
with torch.no_grad():
    expected = model(x).numpy()
    torch.onnx.export(model, x, "/model.onnx", input_names=["image"], output_names=["depth"], opset_version=17, do_constant_folding=True, dynamo=False)
onnx.checker.check_model("/model.onnx")
opts = ort.SessionOptions(); opts.intra_op_num_threads=1; opts.inter_op_num_threads=1
session=ort.InferenceSession("/model.onnx",sess_options=opts,providers=["CPUExecutionProvider"])
actual=session.run(["depth"],{"image":x.numpy()})[0]
np.testing.assert_allclose(actual,expected,atol=1e-3,rtol=1e-3)
print("ONNX export numerical check passed", flush=True)
