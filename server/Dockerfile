FROM node:22-alpine
WORKDIR /app
COPY server.js ./
# /data appartient à l'utilisateur « node » : le volume en hérite à sa création.
RUN mkdir /data && chown node:node /data
ENV DATA_DIR=/data PORT=7080 HOST=0.0.0.0
USER node
VOLUME /data
EXPOSE 7080
CMD ["node", "server.js"]
