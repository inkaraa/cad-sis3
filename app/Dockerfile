# Базовый образ из ECR Public, а не Docker Hub: у Docker Hub лимит анонимных скачиваний
FROM public.ecr.aws/docker/library/node:24-slim
WORKDIR /app
ENV NODE_ENV=production
# npm ci ставит ровно версии из package-lock.json - одинаковая сборка каждый раз
COPY package.json package-lock.json ./
RUN npm ci --omit=dev
COPY server.js ./
USER node
EXPOSE 8080
CMD ["node", "server.js"]
