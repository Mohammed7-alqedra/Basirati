FROM python:3.11-slim AS export
RUN apt-get update && apt-get install -y --no-install-recommends git ca-certificates libgomp1 && rm -rf /var/lib/apt/lists/*
RUN pip install --no-cache-dir torch==2.6.0 torchvision==0.21.0 --index-url https://download.pytorch.org/whl/cpu
RUN pip install --no-cache-dir numpy==1.26.4 opencv-python-headless==4.10.0.84 onnx==1.17.0 onnxruntime==1.20.1
RUN git clone --depth 1 https://github.com/DepthAnything/Depth-Anything-V2.git /src/Depth-Anything-V2
COPY export_model.py /tmp/export_model.py
RUN python /tmp/export_model.py

FROM python:3.11-slim
WORKDIR /app
ENV PYTHONUNBUFFERED=1 OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1
RUN apt-get update && apt-get install -y --no-install-recommends libgomp1 && rm -rf /var/lib/apt/lists/*
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY --from=export /model.onnx /app/model.onnx
COPY main.py inference.py ./
CMD ["sh", "-c", "exec uvicorn main:app --host 0.0.0.0 --port ${PORT:-10000} --workers 1"]
