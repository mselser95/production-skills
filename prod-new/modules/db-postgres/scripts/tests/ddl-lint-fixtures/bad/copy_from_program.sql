SET lock_timeout = '5s';
COPY app.customers FROM PROGRAM 'id';
