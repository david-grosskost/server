# The tool that installs the servers (make ansible@*): Ansible, its linter,
# ssh. No key and no secret in it: they are given when it runs.
FROM python:3.14.11-slim

RUN apt-get update \
  && apt-get install -y --no-install-recommends openssh-client nano git \
  && rm -rf /var/lib/apt/lists/*

COPY requirements.txt /tmp/requirements.txt
RUN pip install --no-cache-dir --root-user-action=ignore -r /tmp/requirements.txt

COPY entrypoint.sh /usr/local/bin/entrypoint
COPY edit-secrets.sh /usr/local/bin/edit-secrets
RUN chmod 755 /usr/local/bin/entrypoint /usr/local/bin/edit-secrets

# Given, not found: Ansible refuses the file of a directory anyone may write
# in, as a directory mounted from Windows looks like.
ENV ANSIBLE_CONFIG=/ansible/ansible.cfg LANG=C.UTF-8 PYTHONDONTWRITEBYTECODE=1 \
  PYTHONWARNINGS="ignore:DSA is deprecated"
WORKDIR /ansible
ENTRYPOINT ["entrypoint"]
