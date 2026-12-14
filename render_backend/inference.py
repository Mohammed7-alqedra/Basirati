import os
import cv2
import numpy as np
import onnxruntime as ort

# Same lower-bound preprocessing as the upstream metric model, for 9:16 portrait.
H, W = 462, 266
cv2.setNumThreads(1)
options = ort.SessionOptions()
options.intra_op_num_threads = 1
options.inter_op_num_threads = 1
options.execution_mode = ort.ExecutionMode.ORT_SEQUENTIAL
options.enable_cpu_mem_arena = False
options.enable_mem_pattern = False
options.graph_optimization_level = ort.GraphOptimizationLevel.ORT_ENABLE_BASIC
session = ort.InferenceSession(os.environ.get("MODEL_PATH", "/app/model.onnx"), sess_options=options, providers=["CPUExecutionProvider"])

def resize_align_corners(depth, h, w):
    # Equivalent coordinate convention to torch bilinear align_corners=True.
    yy = np.linspace(0, depth.shape[0]-1, h, dtype=np.float32)
    xx = np.linspace(0, depth.shape[1]-1, w, dtype=np.float32)
    x0 = np.floor(xx).astype(int); x1 = np.minimum(x0+1, depth.shape[1]-1)
    y0 = np.floor(yy).astype(int); y1 = np.minimum(y0+1, depth.shape[0]-1)
    wx = (xx-x0).astype(np.float32); wy = (yy-y0).astype(np.float32)
    a = depth[:, x0]*(1-wx)+depth[:, x1]*wx
    return (a[y0,:]*(1-wy[:,None])+a[y1,:]*wy[:,None]).astype(np.float32)

def generate_depth_map(image_bgr):
    if image_bgr is None:
        raise ValueError("Image is empty.")
    h,w = image_bgr.shape[:2]
    scale = max(256/h, 256/w)

    def rounded(v):
        r = int(np.round(v/14)*14)
        return int(np.ceil(v/14)*14) if r < 256 else r
    if (rounded(h*scale),rounded(w*scale)) != (H,W):
        raise ValueError(f"Pilot supports 9:16 portrait frames only; received {w}x{h}. No distance returned.")

    rgb = cv2.cvtColor(image_bgr, cv2.COLOR_BGR2RGB)/255.0
    rgb = cv2.resize(rgb,(W,H),interpolation=cv2.INTER_CUBIC)
    rgb = (rgb - [0.485,0.456,0.406])/[0.229,0.224,0.225]
    tensor = np.ascontiguousarray(rgb.transpose(2,0,1)[None],dtype=np.float32)
    depth = session.run(["depth"], {"image": tensor})[0][0]
    if not np.isfinite(depth).all():
        raise ValueError("Invalid model output")
    return resize_align_corners(depth,h,w)
