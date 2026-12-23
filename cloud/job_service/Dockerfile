# A RestoreAI cloud server. Build it in the main folder:  docker build -f cloud/job_service/Dockerfile -t restoreai-cloud .
FROM python:3.11-slim
WORKDIR /app
COPY windows_engine/requirements.txt ./
RUN pip install --no-cache-dir --disable-pip-version-check -r requirements.txt
COPY ai_engine ai_engine
COPY windows_engine windows_engine
COPY cloud cloud
COPY database database
COPY models models
RUN useradd --uid 10001 --no-create-home restoreai && install -d -o restoreai -m 700 /data
USER restoreai
ENV RESTOREAI_DATA=/data PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1
VOLUME /data
EXPOSE 47653
ENTRYPOINT ["python", "-m", "cloud.job_service"]
CMD ["run"]
