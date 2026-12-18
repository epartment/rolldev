# Global Services

After running `roll svc up` for the first time following installation, the following URLs can be used to interact with the UIs for services RollDev runs globally:

* [https://traefik.roll.test/](https://traefik.roll.test/)
* [https://portainer.roll.test/](https://portainer.roll.test/) (Only when Portainer is enabled)
* [https://dnsmasq.roll.test/](https://dnsmasq.roll.test/)
* [https://mailhog.roll.test/](https://mailhog.roll.test/)

Additional services available include:
* New Relic Infrastructure monitoring (when enabled with `--profile newrelic`)

## Customizable Settings

When spinning up global services via `docker-compose` RollDev uses `~/.roll` as the project directory, so the settings below are read from `~/.roll/.env` (which `roll install` creates).

The following options are available (with default values indicated):

* `TRAEFIK_LISTEN=127.0.0.1` may be set to `0.0.0.0` for example to have Traefik accept connections from other devices on the local network.
* `ROLL_RESTART_POLICY=always` may be set to `no` to prevent Docker from restarting these service containers or any other valid [restart policy](https://docs.docker.com/config/containers/start-containers-automatically/#use-a-restart-policy) value.
* `ROLL_SERVICE_DOMAIN=roll.test` may be set to a domain of your choosing if so desired. Please note that this will not currently change network settings or alter `dnsmasq` configuration. Any TLD other than `test` will require DNS resolution be manually configured. The local CA root only issues certificates for `.test` and for the `ROLL_SERVICE_DOMAIN` it was created with: after changing it to a domain outside `.test`, run `roll install --regenerate-ca` so the CA root covers the new domain.
* `ROLL_SERVICE_PORTAINER=1` (as written by `roll install`) may be set to `0` to not run Portainer when running `roll svc up`
* `ROLL_SERVICE_STARTPAGE=1` may be set to `0` to not run the startpage

Portainer starts with one fixed administrator login, the same on every install: user `admin`, password `admin123456789`. It is only reachable through Traefik, which listens on `127.0.0.1` unless `TRAEFIK_LISTEN` says otherwise. Change the password in Portainer if you set `TRAEFIK_LISTEN=0.0.0.0`.

:::{warning}
Setting ``TRAEFIK_LISTEN=0.0.0.0`` can be quite useful in some cases, but be aware that causing Traefik to listen for requests publicly poses a security risk when on public WiFi or networks otherwise outside of your control.
:::

After changing settings in `~/.roll/.env`, please run `roll svc up` to apply.
