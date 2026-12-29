// Orbit's network helper: joins a virtual machine to the network this Mac is on ("bridged").
//
// macOS allows that only to root, or to apps with an entitlement Apple grants separately. Instead
// of running Orbit or QEMU as root, this one small program does the one thing that needs it.
//
//   - launchd starts it when Orbit connects to its socket; it leaves when nothing is bridged.
//   - It talks only to Orbit: the program at the other end must carry Orbit's own signature.
//   - It understands one request, the name of a network interface, and hands back one socket
//     that carries network frames. It reads no files and starts no programs.
//
// Copyright © 2026 Orbit.

#include "frames.h"

#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <bsm/libbsm.h>
#include <dispatch/dispatch.h>
#include <errno.h>
#include <fcntl.h>
#include <launch.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <syslog.h>
#include <time.h>
#include <unistd.h>
#include <vmnet/vmnet.h>

#ifndef ORBIT_TEAM_ID
#error "ORBIT_TEAM_ID is set in project.yml"
#endif

enum { BATCH = 64, MAX_BRIDGES = 16, IDLE_SECONDS = 20, BUFFER = 4 * 1024 * 1024 };

static atomic_int bridges;

struct batch {
    struct vmpktdesc packets[BATCH];
    struct iovec iov[BATCH];
    uint8_t *space;
    size_t size;
};

static int batch_init(struct batch *b, size_t size)
{
    b->size = size;
    b->space = calloc(BATCH, size);
    return b->space != NULL;
}

static void batch_reset(struct batch *b, int count)
{
    for (int i = 0; i < count; i++) {
        b->iov[i] = (struct iovec){ .iov_base = b->space + (size_t)i * b->size, .iov_len = b->size };
        b->packets[i] = (struct vmpktdesc){ .vm_pkt_size = b->size, .vm_pkt_iov = &b->iov[i], .vm_pkt_iovcnt = 1 };
    }
}

// MARK: - Who is asking

/// Only Orbit, signed by its developer. The audit token belongs to the process that connected and
/// can't be reused by another one that gets the same process id.
static int is_orbit(int client)
{
    audit_token_t token;
    socklen_t size = sizeof token;
    if (getsockopt(client, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) != 0 || size != sizeof token) return 0;

    int ok = 0;
    CFDataRef data = CFDataCreate(NULL, (const UInt8 *)&token, sizeof token);
    const void *keys[] = { kSecGuestAttributeAudit }, *values[] = { data };
    CFDictionaryRef who = CFDictionaryCreate(NULL, keys, values, 1, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    SecCodeRef code = NULL;
    SecRequirementRef must = NULL;
    if (SecRequirementCreateWithString(CFSTR("anchor apple generic and identifier \"com.orbitvm.Orbit\""
                                             " and certificate leaf[subject.OU] = \"" ORBIT_TEAM_ID "\""),
                                       kSecCSDefaultFlags, &must) == errSecSuccess
        && SecCodeCopyGuestWithAttributes(NULL, who, kSecCSDefaultFlags, &code) == errSecSuccess) {
        ok = SecCodeCheckValidity(code, kSecCSDefaultFlags, must) == errSecSuccess;
    }
    if (code) CFRelease(code);
    if (must) CFRelease(must);
    CFRelease(who);
    CFRelease(data);
    return ok;
}

// MARK: - Answers

static void say(int client, const char *text)
{
    (void)send(client, text, strlen(text), 0);
}

/// "ok", with the guest's end of the wire attached.
static int hand_over(int client, int wire)
{
    char text[] = "ok\n";
    struct iovec iov = { .iov_base = text, .iov_len = 3 };
    union { struct cmsghdr header; char space[CMSG_SPACE(sizeof(int))]; } control;
    memset(&control, 0, sizeof control);
    struct msghdr message = { .msg_iov = &iov, .msg_iovlen = 1, .msg_control = control.space, .msg_controllen = sizeof control.space };
    struct cmsghdr *c = CMSG_FIRSTHDR(&message);
    c->cmsg_level = SOL_SOCKET;
    c->cmsg_type = SCM_RIGHTS;
    c->cmsg_len = CMSG_LEN(sizeof(int));
    memcpy(CMSG_DATA(c), &wire, sizeof wire);
    return sendmsg(client, &message, 0) == 3;
}

// MARK: - The bridge

/// Only interfaces macOS itself offers for bridging.
static int can_bridge(const char *name)
{
    __block int found = 0;
    xpc_object_t list = vmnet_copy_shared_interface_list();
    if (!list) return 0;
    xpc_array_apply(list, ^bool(size_t index, xpc_object_t value) {
        (void)index;
        const char *one = xpc_string_get_string_ptr(value);
        if (one && strcmp(one, name) == 0) found = 1;
        return !found;
    });
    xpc_release(list);
    return found;
}

static interface_ref start_bridge(const char *name, dispatch_queue_t queue, size_t *max_packet, vmnet_return_t *status)
{
    xpc_object_t wish = xpc_dictionary_create(NULL, NULL, 0);
    xpc_dictionary_set_uint64(wish, vmnet_operation_mode_key, VMNET_BRIDGED_MODE);
    xpc_dictionary_set_string(wish, vmnet_shared_interface_name_key, name);
    // the guest keeps the address Orbit gave it
    xpc_dictionary_set_bool(wish, vmnet_allocate_mac_address_key, false);
    // macOS then checks every frame a guest sends and drops broken ones, instead of trusting them
    xpc_dictionary_set_bool(wish, vmnet_enable_checksum_offload_key, true);

    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block vmnet_return_t result = VMNET_FAILURE;
    __block size_t largest = 0;
    interface_ref bridge = vmnet_start_interface(wish, queue, ^(vmnet_return_t s, xpc_object_t details) {
        result = s;
        if (s == VMNET_SUCCESS && details) largest = (size_t)xpc_dictionary_get_uint64(details, vmnet_max_packet_size_key);
        dispatch_semaphore_signal(done);
    });
    if (bridge) dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    dispatch_release(done);
    xpc_release(wish);
    *status = result;
    if (!bridge || result != VMNET_SUCCESS) return NULL;
    *max_packet = largest >= 1514 && largest <= 65536 ? largest : 1514;
    return bridge;
}

static void stop_bridge(interface_ref bridge, dispatch_queue_t queue)
{
    vmnet_interface_set_event_callback(bridge, VMNET_INTERFACE_PACKETS_AVAILABLE, NULL, NULL);
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    if (vmnet_stop_interface(bridge, queue, ^(vmnet_return_t s) { (void)s; dispatch_semaphore_signal(done); }) == VMNET_SUCCESS)
        dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC));
    dispatch_sync(queue, ^{});   // the last callback is over
}

/// Network to guest. Runs on the bridge's queue. A guest that doesn't keep up loses frames, as on
/// a real network; nothing here waits for long.
static void to_guest(interface_ref bridge, int wire, struct batch *b)
{
    for (;;) {
        int count = BATCH;
        batch_reset(b, count);
        if (vmnet_read(bridge, b->packets, &count) != VMNET_SUCCESS || count <= 0) return;
        for (int i = 0; i < count; i++) {
            size_t size = b->packets[i].vm_pkt_size;
            uint8_t *frame = b->iov[i].iov_base;
            if (size < 14 || size > b->size) continue;
            orbit_finish_checksums(frame, size);
            for (int try = 0; send(wire, frame, size, MSG_DONTWAIT) < 0 && (errno == ENOBUFS || errno == EAGAIN) && try < 20; try++)
                nanosleep(&(struct timespec){ .tv_nsec = 50 * 1000 }, NULL);
        }
    }
}

/// Guest to network. False when the guest is gone.
static int from_guest(interface_ref bridge, int wire, struct batch *b)
{
    int count = 0;
    batch_reset(b, BATCH);
    while (count < BATCH) {
        ssize_t size = recv(wire, b->iov[count].iov_base, b->size, MSG_DONTWAIT);
        if (size < 0) {
            if (errno == EINTR) continue;
            if (errno == EAGAIN || errno == ENOBUFS) break;
            return 0;
        }
        if (size == 0) return 0;
        if (size < 14) continue;
        b->iov[count].iov_len = (size_t)size;
        b->packets[count].vm_pkt_size = (size_t)size;
        count++;
    }
    // one bad frame makes vmnet refuse the call: send the others one by one then
    int sent = count;
    if (count > 0 && vmnet_write(bridge, b->packets, &sent) != VMNET_SUCCESS) {
        for (int i = 0; i < count; i++) {
            int one = 1;
            (void)vmnet_write(bridge, &b->packets[i], &one);
        }
    }
    return 1;
}

static void serve(int client)
{
    char name[32] = { 0 };
    struct timeval patience = { .tv_sec = 5 };
    setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &patience, sizeof patience);
    size_t got = 0;
    while (got < sizeof name - 1 && !strchr(name, '\n')) {
        ssize_t n = recv(client, name + got, sizeof name - 1 - got, 0);
        if (n <= 0) return;
        got += (size_t)n;
    }
    char *end = strchr(name, '\n');
    if (!end) return;
    *end = 0;

    if (!orbit_is_interface_name(name) || !can_bridge(name)) return say(client, "macOS doesn't offer this network interface for bridging.\n");

    dispatch_queue_t queue = dispatch_queue_create("com.orbitvm.bridge", DISPATCH_QUEUE_SERIAL);
    size_t largest = 0;
    vmnet_return_t status;
    interface_ref bridge = start_bridge(name, queue, &largest, &status);
    if (!bridge) {
        char text[80];
        snprintf(text, sizeof text, "macOS refused to bridge to %s (vmnet error %d).\n", name, (int)status);
        say(client, text);
        dispatch_release(queue);
        return;
    }

    int wire[2] = { -1, -1 };
    struct batch in = { 0 }, out = { 0 };
    if (batch_init(&in, largest) && batch_init(&out, largest) && socketpair(AF_UNIX, SOCK_DGRAM, 0, wire) == 0) {
        for (int i = 0; i < 2; i++) {
            int size = BUFFER, small = BUFFER / 4;
            setsockopt(wire[i], SOL_SOCKET, SO_RCVBUF, &size, sizeof size);
            setsockopt(wire[i], SOL_SOCKET, SO_SNDBUF, &small, sizeof small);
        }
        if (hand_over(client, wire[1])) {
            close(wire[1]);
            wire[1] = -1;
            syslog(LOG_NOTICE, "bridging a machine to %s", name);
            struct batch *incoming = &in;
            int guest = wire[0];
            vmnet_interface_set_event_callback(bridge, VMNET_INTERFACE_PACKETS_AVAILABLE, queue, ^(interface_event_t event, xpc_object_t details) {
                (void)event; (void)details;
                to_guest(bridge, guest, incoming);
            });
            // until Orbit hangs up, or the guest's end closes
            for (;;) {
                struct pollfd watch[2] = { { .fd = client, .events = POLLIN }, { .fd = guest, .events = POLLIN } };
                if (poll(watch, 2, -1) < 0) { if (errno == EINTR) continue; break; }
                if (watch[0].revents) break;   // Orbit has nothing more to say, so this is goodbye
                if (watch[1].revents & (POLLERR | POLLNVAL) || (watch[1].revents & POLLHUP && !(watch[1].revents & POLLIN))) break;
                if (watch[1].revents && !from_guest(bridge, guest, &out)) break;
            }
            syslog(LOG_NOTICE, "stopped bridging a machine to %s", name);
        }
    } else {
        say(client, "The network helper is out of memory.\n");
    }
    stop_bridge(bridge, queue);
    dispatch_release(queue);
    for (int i = 0; i < 2; i++) if (wire[i] >= 0) close(wire[i]);
    free(in.space);
    free(out.space);
}

static void *serve_thread(void *argument)
{
    int client = (int)(intptr_t)argument;
    if (is_orbit(client)) serve(client);
    else say(client, "Only a signed copy of Orbit can use the network helper.\n");
    close(client);
    atomic_fetch_sub(&bridges, 1);
    return NULL;
}

int main(void)
{
    signal(SIGPIPE, SIG_IGN);
    int *sockets = NULL;
    size_t count = 0;
    if (launch_activate_socket("Orbit", &sockets, &count) != 0 || count < 1) {
        fputs("Orbit's network helper. macOS starts it when Orbit needs it.\n", stderr);
        return 1;
    }
    int listener = sockets[0];
    free(sockets);

    for (;;) {
        struct pollfd wait = { .fd = listener, .events = POLLIN };
        int ready = poll(&wait, 1, IDLE_SECONDS * 1000);
        if (ready < 0 && errno != EINTR) return 1;
        if (ready <= 0) {
            if (ready == 0 && atomic_load(&bridges) == 0) return 0;   // launchd starts it again
            continue;
        }
        int client = accept(listener, NULL, NULL);
        if (client < 0) continue;
        fcntl(client, F_SETFD, FD_CLOEXEC);
        if (atomic_load(&bridges) >= MAX_BRIDGES) { say(client, "Too many bridged machines.\n"); close(client); continue; }
        atomic_fetch_add(&bridges, 1);
        pthread_t thread;
        if (pthread_create(&thread, NULL, serve_thread, (void *)(intptr_t)client) == 0) pthread_detach(thread);
        else { close(client); atomic_fetch_sub(&bridges, 1); }
    }
}
