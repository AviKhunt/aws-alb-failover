# Load balancing two EC2 instances with an ALB

Two small web servers on AWS behind an Application Load Balancer. One returns "Server 1" and the other returns "Server 2", so you can see which one answered each request. There is also a script that stops one server while requests are still coming in, to check that the other one takes over.

```
            browser or curl
                   |
       Application Load Balancer
         checks /health.html
          /                \
     Server 1            Server 2
     (zone A)            (zone B)
```

## Before you start

You need an AWS account with a default VPC, and the AWS CLI signed in to it. Run `aws login`, or `aws configure` if you use access keys. Everything goes in `us-east-1` unless you set `AWS_REGION`.

## Run it

```bash
./setup.sh      # creates everything and prints the URL
./status.sh     # shows if each server is healthy
./failover.sh   # stops server 1 during live requests, then starts it again
./cleanup.sh    # deletes everything
```

The load balancer and servers are billed by the hour, so run `cleanup.sh` when you are done.

To see both servers by hand, refresh the URL in a browser or run this with your own URL:

```bash
for i in $(seq 10); do curl -s http://YOUR-ALB-DNS; done
```

## What setup.sh creates

- Two `t3.micro` instances on Amazon Linux 2023, each in its own availability zone. nginx is installed on first boot by `user-data.sh`.
- A target group with both instances. It requests `/health.html` every 10 seconds. Two good answers in a row mark a server healthy and two bad ones mark it unhealthy.
- A load balancer listening on port 80.
- Two security groups. The load balancer accepts HTTP from anywhere. The servers only accept HTTP from the load balancer, and SSH is closed.

The ids of everything it creates are saved in a `.state` file. The other scripts read that file, and `cleanup.sh` can use it even if setup stopped halfway.

## How the failover check works

`failover.sh` has three parts:

1. It checks that both servers are healthy, then sends 10 requests.
2. It stops one server and keeps sending requests. It prints a line when EC2 reports the server as stopped and another when the load balancer stops listing it as healthy.
3. It finishes once the other server has answered 10 requests in a row with the stopped server fully stopped. A failed request starts that count over. If it hasn't happened 3 minutes after the stop, the script exits with an error.

At the end it prints how many requests were answered, how many failed, and how long after the stop the other server was answering every request. Then it starts the stopped server again, which it also does if the check fails or you press Ctrl+C. Run `./failover.sh 2` to stop server 2 instead.

A few requests can fail while the server goes down. The load balancer may keep sending traffic to it until it notices the server is gone. A shorter health check interval makes that window smaller but sends more check traffic to the servers.

The check waits for 10 good answers in a row because of what I saw in testing. My first version waited for EC2 to report the server as stopped and then expected every request to succeed. In two runs, a request still went to the stopped server and timed out after that point. In one of them the load balancer had already listed the server as unhealthy too.

## Results

This is the output from a run on 17 December 2026 in `us-east-1`:

```
== Both servers running
15:17:28  200  Server 1
15:17:29  200  Server 2
15:17:29  200  Server 1
15:17:30  200  Server 2
15:17:31  200  Server 2
15:17:32  200  Server 1
15:17:32  200  Server 2
15:17:33  200  Server 1
15:17:34  200  Server 1
15:17:34  200  Server 2

== Stopping server 1 (i-0e90c3803b18ef379)
15:17:37  200  Server 2
15:17:40  502  
15:17:43  502  
15:17:46  200  Server 2
15:17:54  000  
15:17:57  200  Server 2
-- load balancer lists server 1 as unused
15:18:05  000  
-- EC2 reports server 1 as stopped
15:18:07  200  Server 2
15:18:08  200  Server 2
15:18:08  200  Server 2
15:18:09  200  Server 2
15:18:10  200  Server 2
15:18:10  200  Server 2
15:18:11  200  Server 2
15:18:12  200  Server 2
15:18:13  200  Server 2
15:18:13  200  Server 2

23 of 27 requests answered, 4 failed
Server 2 answered every request from 30 seconds after the stop
Starting server 1 again
```

All 10 requests before the stop were answered, and both servers took a share. While server 1 was going down, 4 requests failed. Two got a 502 from the load balancer, and two got no answer before curl gave up after 5 seconds, which shows up as 000. The last failure came back at 15:18:05. From then on server 2 answered every request, starting 30 seconds after the stop command. That makes 23 of 27 answered in total.
