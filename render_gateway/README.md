# Basirati gateway
Deploy as a single Python web service with root directory render_gateway.
Build: pip install -r requirements.txt
Start: uvicorn main:app --host 0.0.0.0 --port $PORT
Set GATEWAY_TOKEN to a private random value. Never commit it.
GET / is gateway liveness; GET /health and POST /estimate-depth forward to Colab.
Register via POST /register with Authorization: Bearer <GATEWAY_TOKEN> and JSON
{"url":"https://YOUR-TUNNEL.trycloudflare.com"}.
Renew registration every 60 seconds while Colab is running. The in-memory
registration expires after 180 seconds and is lost on service restart; renewal
restores it. Keep a single worker. The gateway does not run any AI model.
The registration endpoint is authenticated; inference endpoints retain the
existing Flutter API contract and are public. Do not treat this prototype as
a production or safety-critical service.
