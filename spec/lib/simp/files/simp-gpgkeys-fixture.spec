# Source of the simp-gpgkeys-1-0.noarch.rpm fixture: a package that ships
# key files where the real simp-gpgkeys does. Rebuild it with
#   rpmbuild -bb --define '_rpmdir .' --define '_binary_payload w9.gzdio' --define '_build_name_fmt %%{NAME}-%%{VERSION}-%%{RELEASE}.%%{ARCH}.rpm' simp-gpgkeys-fixture.spec
Summary: simp-gpgkeys test fixture
Name: simp-gpgkeys
Version: 1
Release: 0
License: Apache-2.0
BuildArch: noarch

%description
A stand-in for simp-gpgkeys that holds two placeholder key files.

%install
mkdir -p %{buildroot}/usr/share/simp/GPGKEYS
echo 'fixture key one' > %{buildroot}/usr/share/simp/GPGKEYS/RPM-GPG-KEY-fixture-1
echo 'fixture key two' > %{buildroot}/usr/share/simp/GPGKEYS/RPM-GPG-KEY-fixture-2

%files
/usr/share/simp/GPGKEYS
