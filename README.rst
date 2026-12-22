Foris controller storage module
===============================
This is a storage module for foris-controller

Requirements
============

* python3
* foris-controller

Installation
============

	``python3 setup.py install``

Mounting of /srv
================

/srv is mounted by block-mount. The section ``storage_srv`` in ``/etc/config/fstab`` is created
when the drive is mounted for the first time.

When the drive is disconnected and connected again, it can be mounted only when no program
keeps files on the old one open. List such services in ``/etc/config/storage`` and they will
be stopped and started again::

	config srv 'srv'
		list service 'lxc-auto'

Testing
=======

There is `sripts/self-test.bats` test for
[bats](https://github.com/sstephenson/bats) but it requires elevated
privileges.
